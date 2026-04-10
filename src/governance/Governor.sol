// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "../access/Ownable.sol";
import {Timelock} from "./Timelock.sol";

interface IveVotingPower {
    function balanceOf(address user) external view returns (uint256);
}

contract Governor is Ownable {
    /*
        Governor 是治理流程的编排器。

        一个提案完整生命周期：
        1. propose
        2. vote
        3. succeed / defeat
        4. queue 到 timelock
        5. execute

        中文理解：
        - Governor 负责“投票是否通过”
        - Timelock 负责“通过后也不能立刻执行”
    */
    enum ProposalState {
        Pending,
        Active,
        Succeeded,
        Defeated,
        Queued,
        Executed,
        Cancelled
    }

    /*
        Proposal 表示一个完整治理提案。
        proposer: 发起人。
        target: 执行目标合约。
        value: 调用时附带的 ETH 数量。
        data: 要执行的 calldata。
        descriptionHash: 提案说明的哈希。
        voteStart/voteEnd: 投票窗口。
        forVotes/againstVotes: 赞成票和反对票。
        queued/executed/cancelled: 提案生命周期状态位。
        salt: 送入 Timelock 的唯一操作盐值。
    */
    struct Proposal {
        address proposer;
        address target;
        uint256 value;
        bytes data;
        bytes32 descriptionHash;
        uint256 voteStart;
        uint256 voteEnd;
        uint256 forVotes;
        uint256 againstVotes;
        bool queued;
        bool executed;
        bool cancelled;
        bytes32 salt;
    }

    /*
        Receipt 表示某个投票人在某个提案上的投票记录。
        hasVoted: 是否已经投票。
        support: 投的是赞成还是反对。
        votes: 当时计入的票数。
    */
    struct Receipt {
        bool hasVoted;
        bool support;
        uint256 votes;
    }

    // ProposalTiming: 提案创建时计算出的时间窗口和 Timelock salt。
    struct ProposalTiming {
        uint256 voteStart;
        uint256 voteEnd;
        bytes32 salt;
    }

    // votingDelay: 提案创建后要等多久才能开始投票。
    uint256 public votingDelay = 1 days;
    // votingPeriod: 投票窗口长度。
    uint256 public votingPeriod = 3 days;
    // proposalThreshold: 发起提案所需的最低 ve 投票权。
    uint256 public proposalThreshold;
    // quorumVotes: 提案通过所需的最低赞成票门槛。
    uint256 public quorumVotes;

    // proposalCount: 提案自增编号。
    uint256 public proposalCount;
    // veToken: 治理投票权来源。
    IveVotingPower public immutable veToken;
    // timelock: 提案通过后真正排队和执行操作的时间锁合约。
    Timelock public immutable timelock;

    // proposals: proposalId => 提案详情。
    mapping(uint256 => Proposal) internal proposals;
    // receipts: proposalId => voter => 该 voter 的投票记录。
    mapping(uint256 => mapping(address => Receipt)) public receipts;

    event ProposalCreated(
        uint256 indexed proposalId,
        address indexed proposer,
        address indexed target,
        uint256 value,
        bytes32 descriptionHash,
        uint256 voteStart,
        uint256 voteEnd
    );
    event VoteCast(address indexed voter, uint256 indexed proposalId, bool support, uint256 votes);
    event ProposalQueued(uint256 indexed proposalId, bytes32 operationId);
    event ProposalExecuted(uint256 indexed proposalId);
    event ProposalCancelled(uint256 indexed proposalId);
    event GovernanceParamsUpdated(uint256 votingDelay, uint256 votingPeriod, uint256 proposalThreshold, uint256 quorumVotes);

    error BelowProposalThreshold();
    error InvalidProposal();
    error VotingClosed();
    error VotingNotStarted();
    error AlreadyVoted();
    error ProposalNotSucceeded();
    error InvalidState();

    constructor(address initialOwner, address veToken_, Timelock timelock_) Ownable(initialOwner) {
        veToken = IveVotingPower(veToken_);
        timelock = timelock_;
    }

    function setGovernanceParams(
        uint256 votingDelay_,
        uint256 votingPeriod_,
        uint256 proposalThreshold_,
        uint256 quorumVotes_
    ) external onlyOwner {
        votingDelay = votingDelay_;
        votingPeriod = votingPeriod_;
        proposalThreshold = proposalThreshold_;
        quorumVotes = quorumVotes_;
        emit GovernanceParamsUpdated(votingDelay_, votingPeriod_, proposalThreshold_, quorumVotes_);
    }

    function propose(address target, uint256 value, bytes calldata data, bytes32 descriptionHash)
        external
        returns (uint256 proposalId)
    {
        if (veToken.balanceOf(msg.sender) < proposalThreshold) revert BelowProposalThreshold();

        proposalId = ++proposalCount;
        ProposalTiming memory timing = _proposalTiming(proposalId, target, value, descriptionHash);
        _storeProposal(proposalId, target, value, data, descriptionHash, timing);

        emit ProposalCreated(proposalId, msg.sender, target, value, descriptionHash, timing.voteStart, timing.voteEnd);
    }

    function castVote(uint256 proposalId, bool support) external {
        Proposal storage proposal = _requireProposal(proposalId);
        if (block.timestamp < proposal.voteStart) revert VotingNotStarted();
        if (block.timestamp > proposal.voteEnd) revert VotingClosed();

        Receipt storage receipt = receipts[proposalId][msg.sender];
        if (receipt.hasVoted) revert AlreadyVoted();

        uint256 votes = veToken.balanceOf(msg.sender);
        receipt.hasVoted = true;
        receipt.support = support;
        receipt.votes = votes;

        if (support) {
            proposal.forVotes += votes;
        } else {
            proposal.againstVotes += votes;
        }

        emit VoteCast(msg.sender, proposalId, support, votes);
    }

    function queue(uint256 proposalId) external returns (bytes32 operationId) {
        Proposal storage proposal = _requireProposal(proposalId);
        if (state(proposalId) != ProposalState.Succeeded) revert ProposalNotSucceeded();

        proposal.queued = true;
        operationId = timelock.queue(proposal.target, proposal.value, proposal.data, proposal.salt);

        emit ProposalQueued(proposalId, operationId);
    }

    function execute(uint256 proposalId) external payable {
        Proposal storage proposal = _requireProposal(proposalId);
        if (state(proposalId) != ProposalState.Queued) revert InvalidState();

        proposal.executed = true;
        timelock.execute{value: proposal.value}(proposal.target, proposal.value, proposal.data, proposal.salt);

        emit ProposalExecuted(proposalId);
    }

    function cancel(uint256 proposalId) external {
        Proposal storage proposal = _requireProposal(proposalId);
        if (msg.sender != proposal.proposer && msg.sender != owner) revert InvalidState();
        if (proposal.executed) revert InvalidState();

        proposal.cancelled = true;
        if (proposal.queued) {
            bytes32 operationId = timelock.hashOperation(proposal.target, proposal.value, proposal.data, proposal.salt);
            timelock.cancel(operationId);
        }

        emit ProposalCancelled(proposalId);
    }

    function state(uint256 proposalId) public view returns (ProposalState) {
        /*
            这是治理状态机的核心视图函数。

            状态判断顺序很重要：
            - cancelled / executed 优先级最高
            - queued 次之
            - 再看是否还在投票窗口内
            - 最后根据票数判断 succeeded / defeated

            中文理解：
            提案不是单靠一个 bool 标记状态，而是由时间和票数共同决定。
        */
        Proposal storage proposal = _requireProposal(proposalId);
        if (proposal.cancelled) return ProposalState.Cancelled;
        if (proposal.executed) return ProposalState.Executed;
        if (proposal.queued) return ProposalState.Queued;
        if (block.timestamp < proposal.voteStart) return ProposalState.Pending;
        if (block.timestamp <= proposal.voteEnd) return ProposalState.Active;
        if (proposal.forVotes >= quorumVotes && proposal.forVotes > proposal.againstVotes) {
            return ProposalState.Succeeded;
        }
        return ProposalState.Defeated;
    }

    function proposalVotes(uint256 proposalId) external view returns (uint256 forVotes, uint256 againstVotes) {
        Proposal storage proposal = _requireProposal(proposalId);
        return (proposal.forVotes, proposal.againstVotes);
    }

    function getProposal(uint256 proposalId) external view returns (Proposal memory proposal) {
        proposal = _requireProposal(proposalId);
    }

    function _proposalTiming(uint256 proposalId, address target, uint256 value, bytes32 descriptionHash)
        internal
        view
        returns (ProposalTiming memory timing)
    {
        timing.voteStart = block.timestamp + votingDelay;
        timing.voteEnd = timing.voteStart + votingPeriod;
        timing.salt = keccak256(abi.encode(proposalId, msg.sender, target, value, descriptionHash));
    }

    function _storeProposal(
        uint256 proposalId,
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 descriptionHash,
        ProposalTiming memory timing
    ) internal {
        Proposal storage proposal = proposals[proposalId];
        proposal.proposer = msg.sender;
        proposal.target = target;
        proposal.value = value;
        proposal.data = data;
        proposal.descriptionHash = descriptionHash;
        proposal.voteStart = timing.voteStart;
        proposal.voteEnd = timing.voteEnd;
        proposal.salt = timing.salt;
    }

    function _requireProposal(uint256 proposalId) internal view returns (Proposal storage proposal) {
        proposal = proposals[proposalId];
        if (proposal.proposer == address(0)) revert InvalidProposal();
    }
}
