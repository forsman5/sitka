# Sheepdog commands (playing as the person)

How real handlers work a dog, and what the on-foot companion dog does with it.

## Real-world model

- **Flanks are relative to the flock, not the handler's path.** *Come bye* is
  clockwise around the sheep (the dog leaves off the handler's left); *away to me*
  is counter-clockwise (off the right).
- **Gather = outrun, lift, fetch.** The dog runs wide to the **balance point**
  (the far side of the flock from the handler), lifts the sheep, and fetches them
  to the handler. **Drive** pushes them away from the handler.
- **Stops give the control.** *Lie down* stops the dog, *steady* slows it,
  *walk up* moves it straight in at the sheep, and *that'll do* ends the work.
  Steering is the timing of flank, then stop.

Sources: [Working Aussie Source glossary](https://workingaussiesource.com/?p=859),
[BCCC glossary](https://bccc.pairsite.com/getstart.html),
[AKC, "Use your voice"](https://www.akc.org/sports/herding/articles/use-your-voice/).

## What's implemented

`scripts/on_foot/on_foot_companion.gd` (dog companion only):

| Key | Call | Behaviour |
|---|---|---|
| Z | come bye | Orbit the loose sheep nearest the handler (within 40 m) clockwise at the flock radius + the working distance (default 6 m, never closer than 4 m to the centre). Re-centred every frame. Keeps circling until stopped. |
| C | away to me | Same, counter-clockwise. |
| X | lie down | Stop and eye the nearest sheep. Still pressures them, which holds the flock. |
| R | walk up | Circling: working distance -2 m (min 2). Otherwise: walk at 2.5 m/s straight at the nearest flock, stopping 2 m outside its edge and following as it gives ground, until another command. From the balance point this fetches; from behind the flock it drives. |
| F | get out | Circling: working distance +2 m (max 14; at max the dog circles outside its 10 m scare radius and leaves the sheep alone). Lying down or walking up: back off 4 m, then lie down. |
| H | that'll do | Back to heel. |

The full key list is under Esc > Controls. A HUD line under the hint shows the
dog's current call and working distance.

How the flock centre is found: a flank or walk up locks onto the nearest loose
sheep (not penned, not dead). Every frame after that, the centre is the mean of
the loose sheep within 15 m of the previous centre, and the flock radius is the
farthest of those from it. A sheep that drifts more than 15 m off is dropped.

Each key also plays the handler's real whistle for that call (`assets/audio/whistle/`, CC BY 4.0, Benboncan), at 1.3x speed and -12 dB. The "Walk as..." chooser has a checkbox to turn them off.

With no sheep in range, a flank runs the dog 15 m out to the handler's left
(come bye) or right (away), and it lies down there.

Sheep flee from every member of `OnFootSheep.THREAT_GROUP` (the player and the
companion dog, 10 m scare radius). They sum the pushes from all threats in range,
so a flock squeezed between handler and dog feels both.

Check: `scripts/on_foot/harness/check_dog_commands.gd`. A flank reaches the
balance point in about 7 s (circling is capped at 0.5 rad/s, so a tight orbit is a steady 4 m/s) without getting closer than about 7 m to a sheep.
Lying down there nudges the flock about 2 m and holds it. Walk up then fetches
it from 22 m to 12 m from the handler in about 5 s while it stays bunched.

## Next cuts

1. **Stragglers:** re-gather sheep that drifted out of the flock, and handle a
   split flock (the centre can land between two clumps).
2. **Auto-stop at balance on the first send** (a true outrun), plus *steady*.
3. The dog doesn't avoid water yet.
4. Drive, and shedding a single sheep.
