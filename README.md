# Things to do
- RL AI: shared contract, in-game `LearnedBrain`, deterministic model-pool assignment, advanced units, expansion, and hybrid scripted fallback are implemented; expand action coverage (buildings, technology, orders) next
- Menu: Civilization-style player slots with add/remove and AI/Remote toggles are implemented; network transport for Remote slots is still TODO
- save and load
- Multiplayer, ENet could be used
 
# Ideas

# Bugs
- Shadow of home/house is a bit lower. I think we should recheck all building shadows. Also shadows of units jumping is not excellent.
- We need to stress test defense of towns, I have seen attacking indenpendent towns that they don't defend it completly. The attacking units are in the area of the town and even atacking the townhall and the I don't know if get stuck on the back of the townhall or not even detect him. Because I have seen that they are even idle most of the time.

# Corrections

# Things to check
- Easy to see what kingdom is from the town defended or attacked in the townhall options and by arrows color when town selected

## Clarifications and reminders
- Water is a wall until a realm earns the right to cross it. Turtles swim natively; military units need `Sea Power`; civilians and explorers need `Coastal Boats` *and* at least one coastal town. Two kingdoms only meet when their holdings share a spatial chunk, so an isolated island realm has to leave home before anything can happen. That is why the founding hall grants the first Crown Insight, why a stranded AI researches Seafaring first, why it sends an explorer to sea, why it looks for the next town site across water, and why it raids the independent towns around its capital: the raid is what takes its army out where a neighbour can be met.
- Weather is tuned to hurt a settlement, not delete it. Environment damage is a share of each body's maximum health, so one wildfire no longer executes the labour force and spares the army; fire does the same; and a realm only receives the severity its own era can survive (Minor in era 0, Moderate from era 1, Major from era 2, Cataclysm from era 3), falling back to the strongest weather somebody is ready for. That is why an early town can be hurt by a drought or a flood but is never erased by a cataclysm it had no way to prepare for.
- Towns rest at night instead of stopping: growth slows to `GROWTH_NIGHT_SPEED_PERCENT` rather than freezing for the whole dark half of the cycle, which used to eat a third of every match.
- The AI staffs its fields before it pays for comfort. Job conversions no longer reserve half the town, extra farmers are not hired when there is no field for them, and housing is held back while the realm is saving for its next charter. Expansion needs a town that can spare the settlers, because two towns of three citizens are weaker than one town of eight.
- Raiding independents is what a realm does while it is alone. Once it has met a neighbour the army is kept for a real war, and a leftover raid order is dropped before the war march is issued: a town holds one order at a time, and counting the neutral quarry as a war used to fill the only war slot the brain allows.
- With 2 slices, AI decisions happen every 0.5 s and rendering lags the simulation by up to one slice window. If that feels sluggish, changing UNIT_UPDATE_SLICES is the single knob; 1 restores old responsiveness, 3+ scales further.
- Profiling is opt-in at compile time: `odin build . -define:PROFILING=true` enables instrumentation, `profiler.log` and the periodic `WORLD HASH` (which costs a few ms on a large map). It is disabled by default.
