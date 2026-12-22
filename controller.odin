package main

import "core:fmt"
import "d32"

// A kingdom is driven by a controller, never by the simulation directly.
// Today there are two kinds: the local human (input arrives through the UI)
// and an AI brain. Trained-RL or network controllers can be added as another
// kind and fed through KingdomIssueCommand without touching the simulation.
Controller :: union {
	Human,
	AIBrain,
	LearnedBrain,
	NetworkAI,
}

Human :: struct {}

// AI kingdom driven by the host; commands arrive over the session link.
NetworkAI :: struct {}

AIBrain :: struct {
	decisionTimer:      d32.Value,
	orderTimer:         d32.Value,
	diplomacyTimer:     d32.Value,
	expandTimer:        d32.Value,
	aggression:         u32,
	expansion:          u32,
	warCommitUntilTick: u64,
	truceUntilTick:     u64,
	truceKingdom:       int,
	// Whether the capital can still walk to a rival. A search across the whole
	// landmass is expensive, so the answer is cached and refreshed on a timer
	// instead of being recomputed for every technology decision.
	landRouteTick:  u64,
	landRouteValid: bool,
	landRouteOpen:  bool,
	// A bridge chain is planned one tile at a time, because a builder can only
	// reach a site that touches something walkable. The plan remembers which
	// rival it is creeping toward and how many tiles it has already paid for, so
	// a long ocean is abandoned instead of being paved forever.
	bridgeTick:    u64,
	bridgeGoal:    int,
	bridgeTiles:   int,
	bridgeGaveUp:  u64,
	// Walls are cheap and free, so they need a budget per town and per war.
	wallTownTick:  u64,
	wallCount:     int,
}

// All state-changing actions pass through this command layer. The UI emits
// commands for the local player and the AI emits them for its own kingdom;
// a future network/RL controller can emit the exact same structs.
KingdomCommand :: union {
	CommandQueueConversion,
	CommandRemoveConversion,
	CommandChooseMilestone,
	CommandFoundTown,
	CommandFuseTown,
	CommandBuildCombat,
	CommandAttackTown,
	CommandDefendTown,
	CommandStopAttack,
	CommandStopDefend,
	CommandDeclareWar,
	CommandMakePeace,
	CommandUseOrder,
	CommandAdvanceTech,
}

CommandQueueConversion :: struct {
	town:  int,
	from:  UnitKind,
	to:    UnitKind,
	count: int,
}

CommandRemoveConversion :: struct {
	town:  int,
	from:  UnitKind,
	to:    UnitKind,
	count: int,
}

CommandChooseMilestone :: struct {
	town:   int,
	option: int,
}

CommandFoundTown :: struct {
	town: int,
	x, y: int,
}

CommandFuseTown :: struct {
	town:           int,
	targetKingdom: int,
	targetTown:    int,
}

CommandBuildCombat :: struct {
	town: int,
	kind: BuildingKind,
	x, y: int,
}

CommandAttackTown :: struct {
	town:            int,
	targetKingdom:  int,
	targetTown:     int,
}

CommandDefendTown :: struct {
	town:            int,
	targetKingdom:  int,
	targetTown:     int,
}

CommandStopAttack :: struct {
	town:            int,
	targetKingdom:  int,
	targetTown:     int,
}

CommandStopDefend :: struct {
	town:            int,
	targetKingdom:  int,
	targetTown:     int,
}

CommandDeclareWar :: struct {
	other: int,
}

CommandMakePeace :: struct {
	other: int,
}

CommandUseOrder :: struct {
	kind: OrderKind,
	x, y: d32.Value,
}

// Spend one Crown Insight in a branch. The policy owns research once a realm is
// learned, so it needs the same command the technology panel emits.
CommandAdvanceTech :: struct {
	branch: CrownBranch,
}

// UI commands wait for the next tick. AI commands are issued inside its periodic
// update and take effect immediately, but both are logged with their tick.
CommandSource :: enum {
	Human, // External input; replay it on every peer
	AI, // Recomputed deterministically by every peer
}

// Read-only counters for the balance harness. Every accepted command lands in
// exactly one field, so a match can be summarised without the command log,
// which is trimmed for the session's hash exchange and cannot hold a whole
// match. Nothing reads these during simulation.
KingdomTally :: struct {
	conversions: u64,
	removals:    u64,
	milestones:  u64,
	founded:     u64,
	fused:       u64,
	builds:      u64,
	research:    u64,
	attacks:     u64,
	defends:     u64,
	stopAttacks: u64,
	stopDefends: u64,
	wars:        u64,
	peaces:      u64,
	orders:      u64,
	// Per-kind breakdowns for strategy and balance analysis. Counts are of
	// accepted commands, like the totals above.
	trainTargets:    [UnitKind]u64,
	recallSources:   [UnitKind]u64,
	removalsFrom:    [UnitKind]u64,
	removalsTo:      [UnitKind]u64,
	buildsByKind:    [BuildingKind]u64,
	ordersByKind:    [OrderKind]u64,
	researchBranches: [CrownBranch]u64,
}

QueuedCommand :: struct {
	kingdom:    int,
	command:    KingdomCommand,
	targetTick: u64,
	origin:     u32, // Per-kingdom sender sequence, used for canonical ordering
}

LoggedCommand :: struct {
	tick:     u64,
	sequence: u32, // Unique apply order in this world
	kingdom:  int,
	command:  KingdomCommand,
	accepted: bool,
	source:   CommandSource,
	origin:   u32, // Sender sequence, replayed so peers apply the same order
}

// Local input stamps its own origin. Every peer applies queued commands in
// (tick, kingdom, origin) order, so arrival order never changes the result.
WorldQueueCommand :: proc(w: ^World, kingdom: int, command: KingdomCommand) -> bool {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] do return false
	origin := w.localCommandOrigin[kingdom]
	w.localCommandOrigin[kingdom] += 1
	targetTick := WorldCurrentTick(w)+SESSION_INPUT_DELAY_TICKS
	append(&w.pendingCommands, QueuedCommand {
		kingdom = kingdom,
		command = command,
		targetTick = targetTick,
		origin = origin,
	})
	if w.networkActive {
		append(&w.outgoingCommands, LoggedCommand {
			tick = targetTick,
			kingdom = kingdom,
			command = command,
			accepted = true,
			source = .Human,
			origin = origin,
		})
	}
	return true
}

// Received and replayed commands keep the origin assigned by the issuing peer.
WorldQueueCommandScheduled :: proc(
	w: ^World,
	kingdom: int,
	command: KingdomCommand,
	targetTick: u64,
	origin: u32,
) -> bool {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] do return false
	append(&w.pendingCommands, QueuedCommand {
		kingdom = kingdom,
		command = command,
		targetTick = targetTick,
		origin = origin,
	})
	return true
}

QueuedCommandBefore :: proc(a, b: QueuedCommand) -> bool {
	if a.targetTick != b.targetTick do return a.targetTick < b.targetTick
	if a.kingdom != b.kingdom do return a.kingdom < b.kingdom
	return a.origin < b.origin
}

// Commands whose target tick has arrived are applied in canonical order. Later
// entries stay queued, so late input shifts instead of reordering.
WorldApplyPendingCommands :: proc(w: ^World) {
	// Insertion sort: the queue holds a handful of commands per tick.
	for index in 1..<len(w.pendingCommands) {
		queued := w.pendingCommands[index]
		slot := index
		for slot > 0 && QueuedCommandBefore(queued, w.pendingCommands[slot-1]) {
			w.pendingCommands[slot] = w.pendingCommands[slot-1]
			slot -= 1
		}
		w.pendingCommands[slot] = queued
	}
	current := WorldCurrentTick(w)
	write := 0
	for index in 0..<len(w.pendingCommands) {
		queued := w.pendingCommands[index]
		if queued.targetTick > current {
			w.pendingCommands[write] = queued
			write += 1
			continue
		}
		KingdomIssueCommand(w, queued.kingdom, queued.command, .Human, queued.origin)
	}
	resize(&w.pendingCommands, write)
}

// AI entries only matter for recent hash exchange; human entries are kept for
// recovery. Trimming runs at a fixed tick cadence so every peer stays in sync.
SESSION_AI_LOG_TICKS :: u64(512)
SESSION_TRIM_INTERVAL :: u64(64)

WorldTrimCommandLog :: proc(w: ^World) {
	current := WorldCurrentTick(w)
	if current%SESSION_TRIM_INTERVAL != 0 do return
	write := 0
	for entry in w.commandLog {
		if entry.source == .AI && current > entry.tick &&
			current-entry.tick > SESSION_AI_LOG_TICKS {
			continue
		}
		w.commandLog[write] = entry
		write += 1
	}
	resize(&w.commandLog, write)
}

WorldCommandLogHash :: proc(w: ^World) -> u64 {
	hash: u64 = 0xcbf29ce484222325
	WorldHashValue(&hash, u64(len(w.commandLog)))
	for entry in w.commandLog {
		WorldHashValue(&hash, entry.tick)
		WorldHashValue(&hash, entry.sequence)
		WorldHashValue(&hash, entry.origin)
		WorldHashValue(&hash, entry.kingdom)
		WorldHashValue(&hash, CommandHash(entry.command))
		WorldHashValue(&hash, entry.accepted)
		WorldHashValue(&hash, entry.source)
	}
	return hash
}

// Matches a peer's periodic session hash. A mismatch is a desync marker; the
// recovery path is to rebuild from the config and the retained human log.
WorldCheckPeerHash :: proc(w: ^World, tick: u64, peerHash: u64) -> bool {
	w.peerHashTick = tick
	w.peerHash = peerHash
	w.peerHashSeen = true
	if tick != WorldCurrentTick(w) do return true
	if peerHash == SessionHash(w) do return true
	w.desyncDetected = true
	if profiler.file != nil {
		buffer: [192]u8
		line := fmt.bprintf(
			buffer[:],
			"DESYNC tick=%d local=%016x peer=%016x\n",
			tick,
			SessionHash(w),
			peerHash,
		)
		ProfilerWrite(line)
	}
	return false
}

// Re-applies accepted log entries for one tick while replaying a fresh world.
// Origins are recorded, so the rebuilt queue sorts into the original order.
WorldReplayCommands :: proc(w: ^World, log: []LoggedCommand, tick: u64) {
	for entry in log {
		if entry.tick != tick || !entry.accepted || entry.source != .Human do continue
		WorldQueueCommandScheduled(w, entry.kingdom, entry.command, tick, entry.origin)
	}
}

CommandKindTag :: proc(command: KingdomCommand) -> u8 {
	switch _ in command {
	case CommandQueueConversion: return 0
	case CommandRemoveConversion: return 1
	case CommandChooseMilestone: return 2
	case CommandFoundTown: return 3
	case CommandFuseTown: return 4
	case CommandBuildCombat: return 5
	case CommandAttackTown: return 6
	case CommandDefendTown: return 7
	case CommandStopAttack: return 8
	case CommandStopDefend: return 9
	case CommandDeclareWar: return 10
	case CommandMakePeace: return 11
	case CommandUseOrder: return 12
	case CommandAdvanceTech: return 13
	}
	return 0
}

CommandHash :: proc(command: KingdomCommand) -> u64 {
	hash: u64 = 0xcbf29ce484222325
	WorldHashValue(&hash, CommandKindTag(command))
	switch cmd in command {
	case CommandQueueConversion:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.from)
		WorldHashValue(&hash, cmd.to)
		WorldHashValue(&hash, cmd.count)
	case CommandRemoveConversion:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.from)
		WorldHashValue(&hash, cmd.to)
		WorldHashValue(&hash, cmd.count)
	case CommandChooseMilestone:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.option)
	case CommandFoundTown:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.x)
		WorldHashValue(&hash, cmd.y)
	case CommandFuseTown:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.targetKingdom)
		WorldHashValue(&hash, cmd.targetTown)
	case CommandBuildCombat:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.kind)
		WorldHashValue(&hash, cmd.x)
		WorldHashValue(&hash, cmd.y)
	case CommandAttackTown:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.targetKingdom)
		WorldHashValue(&hash, cmd.targetTown)
	case CommandDefendTown:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.targetKingdom)
		WorldHashValue(&hash, cmd.targetTown)
	case CommandStopAttack:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.targetKingdom)
		WorldHashValue(&hash, cmd.targetTown)
	case CommandStopDefend:
		WorldHashValue(&hash, cmd.town)
		WorldHashValue(&hash, cmd.targetKingdom)
		WorldHashValue(&hash, cmd.targetTown)
	case CommandDeclareWar:
		WorldHashValue(&hash, cmd.other)
	case CommandMakePeace:
		WorldHashValue(&hash, cmd.other)
	case CommandUseOrder:
		WorldHashValue(&hash, cmd.kind)
		WorldHashValue(&hash, cmd.x)
		WorldHashValue(&hash, cmd.y)
	case CommandAdvanceTech:
		WorldHashValue(&hash, cmd.branch)
	}
	return hash
}

CommandLogAppend :: proc(
	w: ^World,
	kingdom: int,
	command: KingdomCommand,
	accepted: bool,
	source: CommandSource,
	origin: u32,
) {
	append(&w.commandLog, LoggedCommand {
		tick = WorldCurrentTick(w),
		sequence = w.commandSequence,
		kingdom = kingdom,
		command = command,
		accepted = accepted,
		source = source,
		origin = origin,
	})
	w.commandSequence += 1
	if accepted && kingdom >= 0 && kingdom < KINGDOMS_CAPACITY {
		tally := &w.commandTally[kingdom]
		switch cmd in command {
		case CommandQueueConversion:
			tally.conversions += 1
			if cmd.from == .Villager {
				tally.trainTargets[cmd.to] += 1
			} else if cmd.to == .Villager {
				tally.recallSources[cmd.from] += 1
			}
		case CommandRemoveConversion:
			tally.removals += 1
			tally.removalsFrom[cmd.from] += 1
			tally.removalsTo[cmd.to] += 1
		case CommandChooseMilestone:     tally.milestones += 1
		case CommandFoundTown:           tally.founded += 1
		case CommandFuseTown:            tally.fused += 1
		case CommandBuildCombat:
			tally.builds += 1
			tally.buildsByKind[cmd.kind] += 1
		case CommandAdvanceTech:
			tally.research += 1
			tally.researchBranches[cmd.branch] += 1
		case CommandAttackTown:          tally.attacks += 1
		case CommandDefendTown:          tally.defends += 1
		case CommandStopAttack:          tally.stopAttacks += 1
		case CommandStopDefend:          tally.stopDefends += 1
		case CommandDeclareWar:          tally.wars += 1
		case CommandMakePeace:           tally.peaces += 1
		case CommandUseOrder:
			tally.orders += 1
			tally.ordersByKind[cmd.kind] += 1
		}
	}
	if profiler.file == nil do return
	buffer: [160]u8
	line := fmt.bprintf(
		buffer[:],
		"COMMAND tick=%d seq=%d origin=%d kingdom=%d kind=%d hash=%016x ok=%v source=%d\n",
		WorldCurrentTick(w),
		w.commandSequence-1,
		origin,
		kingdom,
		CommandKindTag(command),
		CommandHash(command),
		accepted,
		source,
	)
	ProfilerWrite(line)
}

KingdomIssueCommand :: proc(
	w: ^World,
	kingdom: int,
	command: KingdomCommand,
	source := CommandSource.AI,
	origin: u32 = 0,
) -> bool {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] {
		return false
	}
	if source == .AI && w.networkHost do return WorldQueueCommand(w, kingdom, command)

	result := false
	switch cmd in command {
	case CommandQueueConversion:
		result = TownAddConversion(w, kingdom, cmd.town, cmd.from, cmd.to, cmd.count)
	case CommandRemoveConversion:
		result = TownRemoveConversion(w, kingdom, cmd.town, cmd.from, cmd.to, cmd.count)
	case CommandChooseMilestone:
		result = TownChooseMilestone(w, kingdom, cmd.town, cmd.option)
	case CommandFoundTown:
		result = TownStartFounding(w, kingdom, cmd.town, cmd.x, cmd.y)
	case CommandFuseTown:
		result = TownFuse(w, kingdom, cmd.town, cmd.targetKingdom, cmd.targetTown)
	case CommandBuildCombat:
		result = TownStartCombatConstruction(w, kingdom, cmd.town, cmd.kind, cmd.x, cmd.y)
	case CommandAdvanceTech:
		result = AIAdvanceTech(w, kingdom, cmd.branch)
	case CommandAttackTown:
		result = TownStartAttack(w, kingdom, cmd.town, cmd.targetKingdom, cmd.targetTown)
	case CommandDefendTown:
		if WorldTownExists(w, kingdom, cmd.town) {
			TownStartDefending(w, kingdom, cmd.town, cmd.targetKingdom, cmd.targetTown)
			result = true
		}
	case CommandStopAttack:
		if WorldTownExists(w, kingdom, cmd.town) {
			TownStopAttack(w, kingdom, cmd.town, cmd.targetKingdom, cmd.targetTown)
			result = true
		}
	case CommandStopDefend:
		if WorldTownExists(w, kingdom, cmd.town) {
			TownStopDefending(w, kingdom, cmd.town, cmd.targetKingdom, cmd.targetTown)
			result = true
		}
	case CommandDeclareWar:
		result = KingdomDeclareWar(w, kingdom, cmd.other)
	case CommandMakePeace:
		if KingdomAtWar(w, kingdom, cmd.other) {
			KingdomMakePeace(w, kingdom, cmd.other)
			result = true
		}
	case CommandUseOrder:
		result = OrderStart(w, kingdom, cmd.kind, cmd.x, cmd.y)
	}
	CommandLogAppend(w, kingdom, command, result, source, origin)
	return result
}

WorldControllersDeinit :: proc(w: ^World) {
	if w == nil do return
	for kingdom in 0..<KINGDOMS_CAPACITY {
		if w.controllers[kingdom] == nil do continue
		switch &controller in w.controllers[kingdom] {
		case LearnedBrain:
			LearnedBrainDestroy(&controller)
		case Human, AIBrain, NetworkAI:
		}
		w.controllers[kingdom] = {}
	}
}

// Configures who drives each kingdom. `humanKingdoms` is shared by every peer;
// `localKingdom` and `spectator` only describe this screen.
WorldConfigureGame :: proc(
	w: ^World,
	humanKingdoms: bit_set[0..<KINGDOMS_CAPACITY],
	localKingdom: int,
	spectator: bool,
) {
	WorldControllersDeinit(w)
	w.gameOver = false
	w.winnerKingdom = -1
	w.playerKingdom = -1
	w.observerKingdom = -1
	w.humanKingdoms = {}
	w.achievementEventCount = 0

	for kingdom in 0 ..< KINGDOMS_CAPACITY {
		human := kingdom in humanKingdoms && w.kingdomUsed[kingdom]
		if human {
			w.controllers[kingdom] = Human{}
		} else {
			w.controllers[kingdom] = AIBrain{}
			if w.kingdomUsed[kingdom] do AIStateInit(w, kingdom)
		}
		if human do w.humanKingdoms += {kingdom}
	}

	if !spectator && localKingdom >= 0 && localKingdom < KINGDOMS_CAPACITY &&
		localKingdom in w.humanKingdoms {
		w.playerKingdom = localKingdom
		w.observerKingdom = localKingdom
	}
}

// Client setup: the host owns AI controllers and streams their commands.
when MULTIPLAYER {
	WorldConfigureRemoteGame :: proc(w: ^World, humanKingdoms: bit_set[0..<KINGDOMS_CAPACITY], localKingdom: int, spectator: bool) {
		WorldControllersDeinit(w)
		w.gameOver = false
		w.winnerKingdom = -1
		w.playerKingdom = -1
		w.observerKingdom = -1
		w.humanKingdoms = {}
		w.achievementEventCount = 0

		for kingdom in 0 ..< KINGDOMS_CAPACITY {
			human := kingdom in humanKingdoms && w.kingdomUsed[kingdom]
			if human {
				w.controllers[kingdom] = Human{}
			} else {
				w.controllers[kingdom] = NetworkAI{}
			}
			if human do w.humanKingdoms += {kingdom}
		}

		if !spectator && localKingdom >= 0 && localKingdom < KINGDOMS_CAPACITY &&
			localKingdom in w.humanKingdoms {
			w.playerKingdom = localKingdom
			w.observerKingdom = localKingdom
		}
	}
}

WorldTakeoverByAI :: proc(w: ^World, kingdom: int) {
	if w == nil || kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] do return
	if _, human := w.controllers[kingdom].(Human); !human do return
	w.controllers[kingdom] = AIBrain{}
	AIStateInit(w, kingdom)
}

WorldReturnKingdomToHuman :: proc(w: ^World, kingdom: int) {
	if w == nil || kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] do return
	switch &controller in w.controllers[kingdom] {
	case LearnedBrain:
		LearnedBrainDestroy(&controller)
	case Human, AIBrain, NetworkAI:
	}
	w.controllers[kingdom] = Human{}
}

WorldConfigureMigrationHost :: proc(w: ^World, claimed: bit_set[0..<KINGDOMS_CAPACITY]) {
	if w == nil do return
	for kingdom in 0 ..< KINGDOMS_CAPACITY {
		if !w.kingdomUsed[kingdom] do continue
		switch &controller in w.controllers[kingdom] {
		case LearnedBrain:
			LearnedBrainDestroy(&controller)
		case Human, AIBrain, NetworkAI:
		}
		if kingdom in claimed {
			w.controllers[kingdom] = Human{}
		} else {
			w.controllers[kingdom] = AIBrain{}
			AIStateInit(w, kingdom)
		}
	}
	WorldInstallLearnedBrains(w)
}

WorldKingdomHuman :: proc(w: ^World, kingdom: int) -> bool {
	if kingdom < 0 || kingdom >= KINGDOMS_CAPACITY || !w.kingdomUsed[kingdom] { return false }
	_, human := w.controllers[kingdom].(Human)
	return human
}

// The local kingdom the UI is allowed to command. Spectators and eliminated
// players get -1.
WorldLocalKingdom :: proc(w: ^World) -> int {
	if w.playerKingdom >= 0 && WorldKingdomHuman(w, w.playerKingdom) do return w.playerKingdom
	return -1
}

WorldIsSpectating :: proc(w: ^World) -> bool {
	return w.observerKingdom < 0
}

// Hands the local player's kingdom to the AI and reveals the whole map. Used by
// the "continue watching" flow on victory/defeat. Only the local seat changes,
// so other peers' kingdoms keep their controllers.
WorldEnterSpectator :: proc(w: ^World) {
	if w.networkActive {
		// Shared ownership cannot change mid-match, so only the local view changes.
		w.playerKingdom = -1
		w.observerKingdom = -1
		WorldAlertClear(w)
		FogUpdate(w)
		return
	}
	local := w.playerKingdom
	if local >= 0 && local < KINGDOMS_CAPACITY {
		w.humanKingdoms -= {local}
		switch &controller in w.controllers[local] {
		case LearnedBrain:
			LearnedBrainDestroy(&controller)
		case Human, AIBrain, NetworkAI:
		}
		w.controllers[local] = AIBrain{}
		if w.kingdomUsed[local] do AIStateInit(w, local)
	}
	w.playerKingdom = -1
	w.observerKingdom = -1
	WorldAlertClear(w)
	FogUpdate(w)
}

WorldControllersUpdate :: proc(w: ^World, deltaTime: f32) {
	for kingdom in 0 ..< KINGDOMS_CAPACITY {
		if !w.kingdomUsed[kingdom] do continue
		switch &controller in w.controllers[kingdom] {
		case Human:
			// Local input is translated into KingdomCommands by the UI.
		case AIBrain:
			AIControllerUpdate(w, kingdom, deltaTime, &controller)
		case LearnedBrain:
			LearnedControllerUpdate(w, kingdom, deltaTime, &controller)
		case NetworkAI:
			// Host commands arrive through the session link.
		}
	}
}

WorldCheckGameEnd :: proc(w: ^World) {
	if w.gameOver do return

	alive := 0
	winner := -1
	for kingdom in 0 ..< KINGDOMS_CAPACITY {
		if !w.kingdomUsed[kingdom] do continue
		alive += 1
		winner = kingdom
	}

	// A defeated player stops playing immediately, even while AI kingdoms
	// keep fighting. Online peers all end together when one kingdom remains.
	if !w.networkActive && w.playerKingdom >= 0 && !w.kingdomUsed[w.playerKingdom] {
		w.gameOver = true
		w.winnerKingdom = winner
		return
	}

	if alive <= 1 {
		w.gameOver = true
		w.winnerKingdom = winner
	}
}
