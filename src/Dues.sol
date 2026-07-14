// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title Dues — recurring shared-expense autopay
/// @notice Each member escrows funds in their own per-group vault and
///         authorizes the group's collector to pull a fixed share once per
///         period. No more chasing roommates for rent, wifi, or Netflix.
///         Funds are always withdrawable by the member; missed payments are
///         recorded onchain for everyone in the group to see.
contract Dues {
    // ---------------------------------------------------------------- types

    struct Group {
        address collector;   // receives the pulled shares
        uint40 nextDue;      // earliest timestamp the next collection can run
        uint32 period;       // seconds between collections
        uint16 cycle;        // completed collection rounds
        bool active;
        uint256 share;       // wei each member owes per period
        string name;
        address[] members;
    }

    struct Member {
        bool exists;
        uint40 joinedAt;
        uint16 paid;         // cycles paid
        uint16 missed;       // cycles missed
        uint256 balance;     // escrowed funds, withdrawable any time
    }

    // ---------------------------------------------------------------- state

    uint256 public groupCount;
    mapping(uint256 => Group) internal groups;
    mapping(uint256 => mapping(address => Member)) public memberOf;
    mapping(address => uint256[]) internal groupsJoined;
    mapping(address => uint256[]) internal groupsCollected;
    mapping(address => uint256) public claimable; // collector earnings

    uint256 private locked = 1;

    uint256 public constant MAX_MEMBERS = 64;
    uint256 public constant MAX_CYCLES_PER_COLLECT = 12;
    uint32 public constant MIN_PERIOD = 5 minutes;

    // --------------------------------------------------------------- events

    event GroupCreated(uint256 indexed id, address indexed collector, string name, uint256 share, uint32 period, uint40 firstDue);
    event Joined(uint256 indexed id, address indexed member, uint256 deposit);
    event Deposited(uint256 indexed id, address indexed member, uint256 amount);
    event Withdrawn(uint256 indexed id, address indexed member, uint256 amount);
    event Collected(uint256 indexed id, uint16 indexed cycle, uint256 pulled, uint256 paidCount, uint256 missedCount);
    event Missed(uint256 indexed id, uint16 indexed cycle, address indexed member);
    event Left(uint256 indexed id, address indexed member, uint256 refund);
    event Closed(uint256 indexed id);
    event Claimed(address indexed collector, uint256 amount);

    // --------------------------------------------------------------- errors

    error NotFound();
    error NotActive();
    error NotCollector();
    error AlreadyMember();
    error NotMember();
    error TooEarly();
    error BadParams();
    error GroupFull();
    error Insufficient();
    error TransferFailed();
    error Reentrancy();

    modifier nonReentrant() {
        if (locked != 1) revert Reentrancy();
        locked = 2;
        _;
        locked = 1;
    }

    // ----------------------------------------------------------- collector

    /// @notice Create a group. Caller becomes the collector (payee).
    /// @param name      Human label, e.g. "Flat 4B — rent".
    /// @param share     Amount (wei) each member owes per period.
    /// @param period    Seconds between collections (e.g. 30 days).
    /// @param firstDue  Timestamp of the first collection. 0 = now + period.
    function createGroup(string calldata name, uint256 share, uint32 period, uint40 firstDue)
        external
        returns (uint256 id)
    {
        if (share == 0 || period < MIN_PERIOD || bytes(name).length == 0 || bytes(name).length > 96) revert BadParams();
        uint40 due = firstDue == 0 ? uint40(block.timestamp) + period : firstDue;
        if (due < block.timestamp) revert BadParams();

        id = ++groupCount;
        Group storage g = groups[id];
        g.collector = msg.sender;
        g.name = name;
        g.share = share;
        g.period = period;
        g.nextDue = due;
        g.active = true;

        groupsCollected[msg.sender].push(id);
        emit GroupCreated(id, msg.sender, name, share, period, due);
    }

    /// @notice Run collection for every due cycle (bounded). Callable by anyone.
    function collect(uint256 id) external nonReentrant {
        Group storage g = groups[id];
        if (g.collector == address(0)) revert NotFound();
        if (!g.active) revert NotActive();
        if (block.timestamp < g.nextDue) revert TooEarly();

        uint256 rounds;
        uint256 totalPulled;
        while (block.timestamp >= g.nextDue && rounds < MAX_CYCLES_PER_COLLECT) {
            g.cycle += 1;
            uint256 pulled;
            uint256 paidCount;
            uint256 missedCount;
            uint256 n = g.members.length;
            for (uint256 i; i < n; ++i) {
                address a = g.members[i];
                Member storage m = memberOf[id][a];
                if (m.balance >= g.share) {
                    m.balance -= g.share;
                    m.paid += 1;
                    pulled += g.share;
                    paidCount += 1;
                } else {
                    m.missed += 1;
                    missedCount += 1;
                    emit Missed(id, g.cycle, a);
                }
            }
            g.nextDue += g.period;
            totalPulled += pulled;
            emit Collected(id, g.cycle, pulled, paidCount, missedCount);
            rounds += 1;
        }
        if (totalPulled > 0) claimable[g.collector] += totalPulled;
    }

    /// @notice Collector withdraws accumulated earnings (pull over push).
    function claim() external nonReentrant {
        uint256 amt = claimable[msg.sender];
        if (amt == 0) revert Insufficient();
        claimable[msg.sender] = 0;
        (bool ok,) = msg.sender.call{value: amt}("");
        if (!ok) revert TransferFailed();
        emit Claimed(msg.sender, amt);
    }

    /// @notice Stop future collections. Members keep full access to balances.
    function closeGroup(uint256 id) external {
        Group storage g = groups[id];
        if (g.collector == address(0)) revert NotFound();
        if (msg.sender != g.collector) revert NotCollector();
        if (!g.active) revert NotActive();
        g.active = false;
        emit Closed(id);
    }

    // -------------------------------------------------------------- member

    /// @notice Join a group, optionally pre-funding your vault.
    function join(uint256 id) external payable {
        Group storage g = groups[id];
        if (g.collector == address(0)) revert NotFound();
        if (!g.active) revert NotActive();
        if (g.members.length >= MAX_MEMBERS) revert GroupFull();
        Member storage m = memberOf[id][msg.sender];
        if (m.exists) revert AlreadyMember();
        if (msg.sender == g.collector) revert BadParams();

        m.exists = true;
        m.joinedAt = uint40(block.timestamp);
        m.balance = msg.value;
        g.members.push(msg.sender);
        groupsJoined[msg.sender].push(id);
        emit Joined(id, msg.sender, msg.value);
    }

    /// @notice Top up your vault for a group.
    function deposit(uint256 id) external payable {
        Member storage m = memberOf[id][msg.sender];
        if (!m.exists) revert NotMember();
        if (msg.value == 0) revert BadParams();
        m.balance += msg.value;
        emit Deposited(id, msg.sender, msg.value);
    }

    /// @notice Withdraw unused escrow any time. Your money stays your money.
    function withdraw(uint256 id, uint256 amount) external nonReentrant {
        Member storage m = memberOf[id][msg.sender];
        if (!m.exists) revert NotMember();
        if (amount == 0 || amount > m.balance) revert Insufficient();
        m.balance -= amount;
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(id, msg.sender, amount);
    }

    /// @notice Leave a group and take your remaining balance with you.
    function leave(uint256 id) external nonReentrant {
        Group storage g = groups[id];
        Member storage m = memberOf[id][msg.sender];
        if (!m.exists) revert NotMember();

        uint256 refund = m.balance;
        delete memberOf[id][msg.sender];

        uint256 n = g.members.length;
        for (uint256 i; i < n; ++i) {
            if (g.members[i] == msg.sender) {
                g.members[i] = g.members[n - 1];
                g.members.pop();
                break;
            }
        }
        _removeId(groupsJoined[msg.sender], id);

        if (refund > 0) {
            (bool ok,) = msg.sender.call{value: refund}("");
            if (!ok) revert TransferFailed();
        }
        emit Left(id, msg.sender, refund);
    }

    // --------------------------------------------------------------- views

    function getGroup(uint256 id)
        external
        view
        returns (
            address collector,
            string memory name,
            uint256 share,
            uint32 period,
            uint40 nextDue,
            uint16 cycle,
            bool active,
            uint256 memberCount
        )
    {
        Group storage g = groups[id];
        if (g.collector == address(0)) revert NotFound();
        return (g.collector, g.name, g.share, g.period, g.nextDue, g.cycle, g.active, g.members.length);
    }

    function getMembers(uint256 id) external view returns (address[] memory) {
        return groups[id].members;
    }

    function groupsOf(address who) external view returns (uint256[] memory joined, uint256[] memory collecting) {
        return (groupsJoined[who], groupsCollected[who]);
    }

    /// @notice Periods a member can currently cover from their vault.
    function runway(uint256 id, address who) external view returns (uint256) {
        Group storage g = groups[id];
        Member storage m = memberOf[id][who];
        if (g.share == 0 || !m.exists) return 0;
        return m.balance / g.share;
    }

    // ------------------------------------------------------------ internal

    function _removeId(uint256[] storage arr, uint256 id) private {
        uint256 n = arr.length;
        for (uint256 i; i < n; ++i) {
            if (arr[i] == id) {
                arr[i] = arr[n - 1];
                arr.pop();
                break;
            }
        }
    }
}
