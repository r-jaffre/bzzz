import Toybox.Lang;
import Toybox.System;
import Toybox.Test;

// Headless simulator tests: feed SimSensor batches through AutoDetector with
// the same transition rules as StopwatchView and assert the 40 s pool
// scenario (stand 0-3, push 3-5, swim 5-14, brake 14-15, rest 15-35 at the
// wall, push-off 35-40) produces: no rest while swimming, rest at the wall,
// exit at the push-off. Compiled only with `monkeyc -t`, run with
// `monkeydo <prg> fr255 -t BzzzTests`.
class BzzzTests {

    static var debugFrom = -1;
    static function runScenario(det as AutoDetector, secs as Lang.Number) as Lang.Array {
        // returns [[sec, 0=SWIM/1=REST, spanOrExit, backdateOrMoveMs], ...]
        var state = 0;
        var transitions = [];
        var simT = 0;
        for (var sec = 0; sec < secs; sec++) {
            var b = SimSensor.batch(simT, det.sampleRate);
            simT += 1;
            det.ingest(b[:x], b[:y], b[:z], b[:gx], b[:gy], b[:gz], b[:pitch], b[:roll]);
            if (sec >= BzzzTests.debugFrom) {
                System.println("t=" + sec + " st=" + state + " span=" + det.windowSpanM() + " mg=" + det.lastMeanMG + " vx=" + det.vx + " p=" + det.px + " pitchF=" + det.pitchF * 57.2958 + " rollF=" + det.rollF * 57.2958);
            }
            if (state == 0) {
                if (det.inBubble()) {
                    state = 1;
                    transitions.add([sec, 1, det.windowSpanM(), det.backdateMs()]);
                    det.clearWindow();
                }
            } else {
                var ed = det.exitDispM();
                if (det.exitTriggered() || det.moveMs >= AutoDetector.MOVE_ONSET_MS) {
                    state = 0;
                    transitions.add([sec, 0, ed, det.moveMs]);
                    det.clearWindow();
                }
            }
        }
        return transitions;
    }

    (:test)
    static function testPoolScenario(t as Test) as Lang.Boolean {
        var det = new AutoDetector(25, 50);
        det.windowMs = 5000;
        var tr = BzzzTests.runScenario(det, 120);
        for (var i = 0; i < tr.size(); i++) {
            System.println("transition t=" + tr[i][0] + " " + (tr[i][1] == 1 ? "REST" : "SWIM") +
                " val=" + tr[i][2] + " bd/move=" + tr[i][3]);
        }
        // expect per 40 s cycle: REST once (after wall arrival ~15), SWIM once (push-off ~35)
        var rests = [];
        var swims = [];
        for (var i = 0; i < tr.size(); i++) {
            if (tr[i][1] == 1) { rests.add(tr[i]); } else { swims.add(tr[i]); }
        }
        System.println("rests=" + rests.size() + " swims=" + swims.size());
        t.assert(rests.size() >= 1);
        t.assert(swims.size() >= 1);
        for (var i = 0; i < rests.size(); i++) {
            var sec = rests[i][0] as Lang.Number;
            var c = sec % 40;
            // no rest while swimming (3..15); rest only after wall arrival
            System.println("REST t=" + sec + " c=" + c + " span=" + rests[i][2] + " bd=" + rests[i][3]);
            t.assert(!(c >= 5 && c < 14)); // never while swimming (push 3-5, swim 5-14)
            t.assert(rests[i][2] < AutoDetector.BUBBLE_M);
            t.assert((rests[i][3] as Lang.Number) <= 12000);
        }
        for (var i = 0; i < swims.size(); i++) {
            var sec = swims[i][0] as Lang.Number;
            var c = sec % 40;
            // exit must be at the push-off (35..40) or right after a rest
            System.println("SWIM t=" + sec + " c=" + c + " exit=" + swims[i][2]);
            t.assert((c >= 35 && c < 40) || (c >= 3 && c < 10)); // exit at a push-off
        }
        return true;
    }

    // Generic runner: scenario id, threshold, seconds. Returns transitions.
    static function runScenarioMode(scenario as Lang.Number, threshold as Lang.Number, secs as Lang.Number) as Lang.Array {
        SimSensor.scenario = scenario;
        var det = new AutoDetector(25, threshold);
        det.windowMs = 5000;
        var tr = BzzzTests.runScenario(det, secs);
        SimSensor.scenario = 0;
        return tr;
    }

    (:test)
    static function testSlowLength(t as Test) as Lang.Boolean {
        // 25 m at 0.5 m/s (~50 s), normal kicks: no rest while swimming,
        // rest at the far wall, exit at push-off.
        SimSensor.kickAmp = 1.0;
        var tr = BzzzTests.runScenarioMode(1, 50, 140);
        for (var i = 0; i < tr.size(); i++) {
            System.println("slow transition t=" + tr[i][0] + " " + (tr[i][1] == 1 ? "REST" : "SWIM") + " val=" + tr[i][2]);
        }
        var rests = 0;
        var farWallRest = 0;
        for (var i = 0; i < tr.size(); i++) {
            var sec = tr[i][0] as Lang.Number;
            var c = sec % 70;
            if (tr[i][1] == 1) {
                rests++;
                System.println("slow REST t=" + sec + " c=" + c);
                if (c >= 55 && c < 67) { farWallRest++; }
            }
        }
        t.assert(rests >= 1);
        t.assert(farWallRest >= 1); // rest at the far wall must be detected
        return true;
    }

    (:test)
    static function testMidPoolRest(t as Test) as Lang.Boolean {
        // Rest in the middle of the pool (no wall): position-based rest must
        // still fire, because the bubble does not care where the wall is.
        SimSensor.kickAmp = 1.0;
        var tr = BzzzTests.runScenarioMode(2, 50, 100);
        for (var i = 0; i < tr.size(); i++) {
            System.println("midpool transition t=" + tr[i][0] + " " + (tr[i][1] == 1 ? "REST" : "SWIM") + " val=" + tr[i][2]);
        }
        var rests = 0;
        for (var i = 0; i < tr.size(); i++) {
            var sec = tr[i][0] as Lang.Number;
            var c = sec % 50;
            if (tr[i][1] == 1) {
                rests++;
                t.assert(c >= 22 || c < 8); // after the mid-pool stop, or standing at the start wall
            }
        }
        t.assert(rests >= 1);
        return true;
    }

    (:test)
    static function testTurnIsNotRest(t as Test) as Lang.Boolean {
        // 2 s wall touch per length (a turn) must NOT declare rest; only the
        // long stop at the end of the loop may.
        SimSensor.kickAmp = 1.0;
        var tr = BzzzTests.runScenarioMode(3, 50, 80);
        for (var i = 0; i < tr.size(); i++) {
            var sec = tr[i][0] as Lang.Number;
            var c = sec % 40;
            System.println("turn transition t=" + sec + " c=" + c + " " + (tr[i][1] == 1 ? "REST" : "SWIM"));
            if (tr[i][1] == 1) {
                t.assert(!(c >= 15 && c < 18)); // never during the 2 s turn itself
            }
        }
        return true;
    }

    (:test)
    static function testGyroBiasStillRests(t as Test) as Lang.Boolean {
        // Hardware gyros have bias (~0.5 deg/s): with 0.5 deg/s bias on the
        // roll axis, rest at the wall must still be detected (span < 1.5 m)
        // and exit at push-off must still fire.
        SimSensor.gyroBias = 0.5;
        SimSensor.kickAmp = 1.0;
        var tr = BzzzTests.runScenarioMode(0, 50, 80);
        SimSensor.gyroBias = 0.0;
        for (var i = 0; i < tr.size(); i++) {
            System.println("bias transition t=" + tr[i][0] + " " + (tr[i][1] == 1 ? "REST" : "SWIM") + " val=" + tr[i][2]);
        }
        var rests = 0;
        var swims = 0;
        for (var i = 0; i < tr.size(); i++) {
            var c = (tr[i][0] as Lang.Number) % 40;
            if (tr[i][1] == 1) {
                rests++;
                t.assert(!(c >= 5 && c < 14)); // never while swimming
                t.assert(tr[i][2] < AutoDetector.BUBBLE_M);
            } else {
                swims++;
                t.assert((c >= 35 && c < 40) || (c >= 3 && c < 10));
            }
        }
        t.assert(rests >= 1);
        t.assert(swims >= 1);
        return true;
    }

    (:test)
    static function testArmShakeExitsRest(t as Test) as Lang.Boolean {
        // Standing still -> rest; vigorous in-place arm shake (no translation)
        // -> exit to swim via sustained strong motion (~3 s); stop -> rest again.
        SimSensor.scenario = 5;
        SimSensor.gyroBias = 0.0;
        SimSensor.kickAmp = 1.0;
        var det = new AutoDetector(25, 50);
        det.windowMs = 3000;
        var state = 0; // 0 swim, 1 rest
        var restAt = -1;
        var exitAt = -1;
        var restAgainAt = -1;
        var simT = 0;
        for (var sec = 0; sec < 30; sec++) {
            var b = SimSensor.batch(simT, det.sampleRate);
            simT += 1;
            det.ingest(b[:x], b[:y], b[:z], b[:gx], b[:gy], b[:gz], b[:pitch], b[:roll]);
            if (state == 0) {
                if (det.inBubble()) { state = 1; if (restAt < 0) { restAt = sec; } else { restAgainAt = sec; } det.clearWindow(); }
            } else {
                if (det.exitTriggered() || det.moveMs >= AutoDetector.MOVE_ONSET_MS) {
                    state = 0; if (exitAt < 0) { exitAt = sec; }
                    det.clearWindow();
                }
            }
        }
        SimSensor.scenario = 0;
        System.println("shake restAt=" + restAt + " exitAt=" + exitAt + " restAgainAt=" + restAgainAt);
        t.assert(restAt >= 2 && restAt <= 6);       // standing still rests after the delay
        t.assert(exitAt >= 12 && exitAt <= 17);      // shake exits within ~3 s of strong motion
        t.assert(restAgainAt >= 19 && restAgainAt <= 24); // and rest resumes after stopping
        return true;
    }

    (:test)
    static function testStandingStillReachesRest(t as Test) as Lang.Boolean {
        // Pressing START and standing still at the wall MUST reach rest after
        // the rest delay (user expectation: still = resting).
        SimSensor.scenario = 4;
        SimSensor.gyroBias = 0.0;
        var det = new AutoDetector(25, 50);
        det.windowMs = 5000;
        var restedAt = -1;
        var simT = 0;
        for (var sec = 0; sec < 12; sec++) {
            var b = SimSensor.batch(simT, det.sampleRate);
            simT += 1;
            det.ingest(b[:x], b[:y], b[:z], b[:gx], b[:gy], b[:gz], b[:pitch], b[:roll]);
            if (det.inBubble() && restedAt < 0) { restedAt = sec; }
        }
        SimSensor.scenario = 0;
        System.println("standing restedAt=" + restedAt + " span=" + det.windowSpanM());
        t.assert(restedAt >= 3 && restedAt <= 10);
        return true;
    }
}
