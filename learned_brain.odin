package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import nn "poseidon/nn"

RL_POLICY_DIR :: #config(RL_POLICY_DIR, "models")
RL_POLICY_SUFFIX :: ".policy"
RL_POLICY_FILE_LIMIT :: 64 * 1024 * 1024

LearnedBrain :: struct {
	runtime: nn.PolicyRuntime(RL_MODEL_LAYERS, RL_MODEL_WIDTH, RL_MODEL_BATCH_CAPACITY),
	brain: AIBrain,
	modelTag: u64,
	ready: bool,
	// A policy trained before the contract grew builds fewer action kinds than
	// the game now offers. The model's input width is pinned to the observation
	// set, so anything trained before the observation expansion is rejected at
	// load; a model trained after it still plays, with the action kinds it never
	// learned masked out. That keeps a policy usable across action-only growth.
	actionCount: int,
}

LearnedReadFile :: proc(path: string) -> (data: []u8, ok: bool) {
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil do return nil, false
	if len(bytes) == 0 || len(bytes) > RL_POLICY_FILE_LIMIT {
		delete(bytes)
		return nil, false
	}
	return bytes, true
}

LearnedPolicyTag :: proc(bytes: []u8) -> u64 {
	hash: u64 = 0xcbf29ce484222325
	for byte in bytes {
		hash = (hash ~ u64(byte))*0x100000001b3
	}
	return hash
}

LearnedBrainInitBytes :: proc(learned: ^LearnedBrain, bytes: []u8, seed: u64, kingdom: int) -> bool {
	if learned == nil || len(bytes) == 0 || len(bytes) > RL_POLICY_FILE_LIMIT do return false
	options := nn.PolicyRuntimeOptionsDefault(RL_OBSERVATION_WIDTH)
	options.randomSeed = seed ~ (u64(kingdom+1)*0x9E3779B97F4A7C15)
	if options.randomSeed == 0 do options.randomSeed = 1
	if nn.PolicyRuntimeInit(&learned.runtime, bytes, options) != .None {
		_ = nn.PolicyRuntimeDestroy(&learned.runtime)
		return false
	}
	actionCount := nn.PolicyRuntimeActionCount(&learned.runtime)
	if actionCount <= 0 || actionCount > RL_ACTION_COUNT {
		_ = nn.PolicyRuntimeDestroy(&learned.runtime)
		return false
	}
	learned.actionCount = actionCount
	learned.modelTag = LearnedPolicyTag(bytes)
	learned.ready = true
	return true
}

LearnedBrainInit :: proc(learned: ^LearnedBrain, path: string, seed: u64, kingdom: int) -> bool {
	if learned == nil do return false
	bytes, readOk := LearnedReadFile(path)
	if !readOk do return false
	defer delete(bytes)
	return LearnedBrainInitBytes(learned, bytes, seed, kingdom)
}

LearnedBrainDestroy :: proc(learned: ^LearnedBrain) {
	if learned == nil do return
	_ = nn.PolicyRuntimeDestroy(&learned.runtime)
	learned.ready = false
}

LearnedModelPaths :: proc(dir: string) -> (paths: [dynamic]string, ok: bool) {
	infos, err := os.read_all_directory_by_path(dir, context.allocator)
	if err != nil do return paths, false
	defer os.file_info_slice_delete(infos, context.allocator)
	paths = make([dynamic]string, 0, 8)
	for info in infos {
		if info.type != .Regular do continue
		if !strings.has_suffix(info.name, RL_POLICY_SUFFIX) do continue
		path := strings.clone(info.fullpath, context.allocator) or_continue
		append(&paths, path)
	}
	slice.sort(paths[:])
	return paths, len(paths) > 0
}

LearnedModelPathsDestroy :: proc(paths: ^[dynamic]string) {
	if paths == nil do return
	for path in paths^ do delete(path)
	delete(paths^)
	paths^ = nil
}

LearnedPolicySource :: struct {
	name:  string,
	bytes: []u8, // Embedded bytes when set; otherwise name is read from disk
}

// Demo builds embed this compile-time policy list instead of scanning a folder.
// Edit the entries or override the prefix with -define:DEMO_POLICY_DIR=...
// (the full game keeps scanning RL_POLICY_DIR at runtime).
when DEMO {
	RL_DEMO_POLICY_DIR :: #config(DEMO_POLICY_DIR, "models/demo")
	RL_DEMO_POLICIES := [?]LearnedPolicySource{
		{"balanced.policy", #load(RL_DEMO_POLICY_DIR + "/balanced.policy")},
		{"defensive.policy", #load(RL_DEMO_POLICY_DIR + "/defensive.policy")},
	}
}

LearnedInstallPool :: proc(w: ^World, sources: []LearnedPolicySource) {
	poolCount := len(sources)+1
	for kingdom in 0..<KINGDOMS_CAPACITY {
		if !w.kingdomUsed[kingdom] do continue
		switch &controller in w.controllers[kingdom] {
		case AIBrain:
			brain := controller
			start := int(WorldNoiseHashInt(kingdom, 73, w.seed) % u32(poolCount))
			for attempt in 0..<poolCount {
				index := (start+attempt)%poolCount
				if index == 0 {
					fmt.printf("AI kingdom %d uses scripted AI\n", kingdom)
					break
				}
				source := sources[index-1]
				w.controllers[kingdom] = LearnedBrain{brain = brain}
				installed := false
				switch &learned in w.controllers[kingdom] {
				case LearnedBrain:
					if len(source.bytes) > 0 {
						installed = LearnedBrainInitBytes(&learned, source.bytes, w.seed, kingdom)
					} else {
						installed = LearnedBrainInit(&learned, source.name, w.seed, kingdom)
					}
				case Human, AIBrain, NetworkAI:
				}
				if installed {
					fmt.printf("AI kingdom %d uses %s\n", kingdom, source.name)
					break
				}
				switch &learned in w.controllers[kingdom] {
				case LearnedBrain:
					LearnedBrainDestroy(&learned)
				case Human, AIBrain, NetworkAI:
				}
				w.controllers[kingdom] = brain
			}
		case Human, LearnedBrain, NetworkAI:
		}
	}
}

// Installs a learned brain or keeps the scripted AI. The pool contains the
// scripted AI plus every valid model; selection is deterministic from the match
// seed so all peers choose the same controller. Incompatible files are skipped.
WorldInstallLearnedBrains :: proc(w: ^World) {
	if w == nil do return
	when DEMO {
		sources: [len(RL_DEMO_POLICIES)]LearnedPolicySource
		count := 0
		for policy in RL_DEMO_POLICIES {
			if len(policy.bytes) == 0 || len(policy.bytes) > RL_POLICY_FILE_LIMIT do continue
			sources[count] = policy
			count += 1
		}
		slice.sort_by(sources[:count], proc(a, b: LearnedPolicySource) -> bool {
			return a.name < b.name
		})
		LearnedInstallPool(w, sources[:count])
	} else {
		paths, _ := LearnedModelPaths(RL_POLICY_DIR)
		defer LearnedModelPathsDestroy(&paths)
		sources := make([dynamic]LearnedPolicySource, 0, len(paths))
		defer delete(sources)
		for path in paths {
			append(&sources, LearnedPolicySource{name = path})
		}
		LearnedInstallPool(w, sources[:])
	}
}

LearnedManageOtherTowns :: proc(w: ^World, kingdom, capital: int, brain: ^AIBrain) {
	counts: [TOWN_CAPACITY][UnitKind]int
	for unitSlot in 0..<w.unitHighWater {
		if !w.unitUsed[unitSlot] || w.units.type[unitSlot] == nil do continue
		if w.units.kingdome[unitSlot] != kingdom do continue
		townSlot := w.units.town[unitSlot]
		if townSlot < 0 || townSlot >= TOWN_CAPACITY do continue
		counts[townSlot][UnitKindOf(w.units.type[unitSlot])] += 1
	}
	for townSlot in 0..<TOWN_CAPACITY {
		if !w.kingdoms[kingdom].townUsed[townSlot] || townSlot == capital do continue
		town := &w.kingdoms[kingdom].towns[townSlot]
		if town.milestonePending {
			option := AIChooseMilestoneOption(w, kingdom, townSlot, brain)
			_ = KingdomIssueCommand(w, kingdom, CommandChooseMilestone{town = townSlot, option = option})
		}
		AITownEconomy(w, kingdom, townSlot, &counts[townSlot], brain)
		AITryCombatBuilding(w, kingdom, townSlot, &counts[townSlot], brain)
		// The policy commands the capital's attack orders. Non-capital towns keep
		// their economy and construction moving, and during a war they also send
		// their share toward the nearest enemy town instead of sitting in garrison.
		for other in 0..<KINGDOMS_CAPACITY {
			if other == kingdom || other == NEUTRAL_KINGDOM do continue
			if !KingdomAtWar(w, kingdom, other) do continue
			targetTown := AINearestTownOf(w, other, kingdom)
			if targetTown < 0 do continue
			if town.attackOrders[other][targetTown] || town.orderCount >= 3 do continue
			_ = KingdomIssueCommand(w, kingdom, CommandAttackTown{
				town = townSlot, targetKingdom = other, targetTown = targetTown,
			})
		}
	}
}

// The scripted half of a learned kingdom is now only bookkeeping and the
// economy of every town except the capital. Everything else a player can do —
// researching a branch, firing an order, raising a bridge or a wall — is an
// action the policy must pick for itself, so the model is measured against the
// same rulebook the scripted AI and the human play by.
// Runs every tick: keeps the brain's timers ticking for the scripted towns.
LearnedAssistOrders :: proc(w: ^World, kingdom: int, brain: ^AIBrain, deltaTime: f32) {
	if w == nil || brain == nil do return
	_, _, _, _ = AIBrainTimersUpdate(w, kingdom, deltaTime, brain)
}

// Runs once per policy decision: the other towns only.
LearnedAssistDecision :: proc(
	w: ^World,
	kingdom: int,
	brain: ^AIBrain,
	capital: int,
	counts: ^[UnitKind]int,
) {
	if w == nil || brain == nil do return
	LearnedManageOtherTowns(w, kingdom, capital, brain)
}

LearnedControllerUpdate :: proc(w: ^World, kingdom: int, deltaTime: f32, learned: ^LearnedBrain) {
	if learned == nil do return
	if !learned.ready {
		AIControllerUpdate(w, kingdom, deltaTime, &learned.brain)
		return
	}
	LearnedAssistOrders(w, kingdom, &learned.brain, deltaTime)
	if WorldCurrentTick(w)%u64(RL_DECISION_TICKS) != 0 do return
	opponent := RLNearestOpponent(w, kingdom)
	if opponent < 0 do return
	snapshot := RLCollect(w, kingdom, opponent)
	if snapshot.capital < 0 do return
	LearnedAssistDecision(w, kingdom, &learned.brain, snapshot.capital, &snapshot.counts)
	observation: [RL_OBSERVATION_WIDTH]f32
	RLEncode(w, &snapshot, &observation)
	legal, commands := RLCandidates(w, kingdom, opponent, &snapshot)
	action, _, actionError := nn.PolicyRuntimeAction(&learned.runtime, observation[:], legal[:learned.actionCount], .Greedy)
	if actionError != .None do return
	if action < 0 || action >= RL_ACTION_COUNT || !legal[action] do return
	if action != int(RLAction.Wait) {
		_ = KingdomIssueCommand(w, kingdom, commands[action], .AI)
	}
}
