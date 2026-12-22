package main

AchievementCategory :: enum {
	Growth,
	Crown,
	War,
	Diplomacy,
	World,
	Mastery,
	Online,
}

AchievementID :: enum {
	FirstTown,
	FiveTowns,
	FuseTowns,
	FirstMilestone,
	FirstTech,
	AllBranches,
	AllTech,
	FinalEra,
	FirstWar,
	FirstPeace,
	FirstOrder,
	SiegeBreaker,
	TownHallFallen,
	WinMatch,
	UntouchedCrown,
	WeatherTheStorm,
	HundredHearths,
	OnlineMatch,
	OnlineHost,
}

AchievementPlan :: struct {
	key:         string,
	name:        string,
	description: string,
	category:    AchievementCategory,
}

ACHIEVEMENT_PLAN := [AchievementID]AchievementPlan{
	.FirstTown = {
		key = "found_town",
		name = "A Second Crown",
		description = "Found a new town.",
		category = .Growth,
	},
	.FiveTowns = {
		key = "five_towns",
		name = "Petty King",
		description = "Control five towns at once.",
		category = .Growth,
	},
	.FuseTowns = {
		key = "fuse_towns",
		name = "One Realm, One Crown",
		description = "Fuse two era 5 towns into a district.",
		category = .Growth,
	},
	.FirstMilestone = {
		key = "first_milestone",
		name = "Marked by History",
		description = "Choose a reward at a town milestone.",
		category = .Growth,
	},
	.FirstTech = {
		key = "first_tech",
		name = "Crown Scholar",
		description = "Unlock a Crown technology.",
		category = .Crown,
	},
	.AllBranches = {
		key = "all_branches",
		name = "Five Pillars",
		description = "Unlock a technology in every Crown branch.",
		category = .Crown,
	},
	.AllTech = {
		key = "all_tech",
		name = "Crown Complete",
		description = "Research every Crown technology.",
		category = .Crown,
	},
	.FinalEra = {
		key = "final_era",
		name = "Crown of Ages",
		description = "Lead a town to the final era.",
		category = .Growth,
	},
	.FirstWar = {
		key = "first_war",
		name = "Cry Havoc",
		description = "Declare war on another realm.",
		category = .War,
	},
	.FirstPeace = {
		key = "first_peace",
		name = "A Quiet Crown",
		description = "Make peace with a rival realm.",
		category = .Diplomacy,
	},
	.FirstOrder = {
		key = "first_order",
		name = "By Royal Decree",
		description = "Fire an Order ability.",
		category = .War,
	},
	.SiegeBreaker = {
		key = "siege_breaker",
		name = "Breaking Stone",
		description = "Destroy an enemy building with a siege unit.",
		category = .War,
	},
	.TownHallFallen = {
		key = "town_hall_fallen",
		name = "Heads Will Roll",
		description = "Destroy an enemy town hall.",
		category = .War,
	},
	.WinMatch = {
		key = "win_match",
		name = "Compania Real",
		description = "Win a match.",
		category = .Mastery,
	},
	.UntouchedCrown = {
		key = "untouched_crown",
		name = "Untouched Crown",
		description = "Win a match without losing a town.",
		category = .Mastery,
	},
	.WeatherTheStorm = {
		key = "weather_the_storm",
		name = "Weather the Storm",
		description = "Survive a Cataclysm with your capital standing.",
		category = .World,
	},
	.HundredHearths = {
		key = "hundred_hearths",
		name = "A Hundred Hearths",
		description = "Reach 100 citizens in one town.",
		category = .Growth,
	},
	.OnlineMatch = {
		key = "online_match",
		name = "Two Crowns",
		description = "Finish an online match.",
		category = .Online,
	},
	.OnlineHost = {
		key = "online_host",
		name = "Seat of Power",
		description = "Host an online match.",
		category = .Online,
	},
}
