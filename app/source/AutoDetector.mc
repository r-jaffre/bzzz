import Toybox.Lang;
import Toybox.Math;

// Rest detector based on RELATIVE POSITION ("the bubble"), not just stillness.
//
// Position comes from double-integrating linear acceleration. Attitude for
// gravity removal:
//   1. gyroscope + complementary filter (preferred): gyro integrates
//      roll/pitch, the accelerometer corrects them only when |a| ~ g. This is
//      the only path that keeps linear acceleration visible during kicks —
//      accel-derived pitch/roll tilt with the acceleration and eat it.
//   2. system pitch/roll arrays (AccelerometerData includePitch/includeRoll)
//      when no gyro is available.
//   3. EMA-gravity high-pass, 3D, as last fallback.
// Yaw is unobservable without a magnetometer, but every metric below is a
// distance, which is rotation-invariant, so yaw is irrelevant.
//
// Drift guards: ZUPT (velocity zeroed on quiet batches that are already slow,
// so a glide's velocity survives), a velocity leak (LEAK_PER_SEC), and a
// sanity clamp on speed.
//
// Classification (unchanged, proven on hardware): mean over each sample of
//   |x - gx| + |y - gy| + |z - gz|   (milli-G, EMA gravity, tau ~1 s)
//   quiet:   meanMG <= thresholdMG
//   strong:  meanMG >= thresholdMG * MOTION_FACTOR (real swimming)
//   middle:  in between (tremor, arm fidget at the wall)
//
// The bubble: one position entry is recorded per batch; the sliding window of
// windowMs (the "rest delay" setting) must have a diameter (max pairwise
// distance) < BUBBLE_M and contain no strong second to count as "in bubble".
//   - SWIM -> REST when inBubble() holds (window fully inside the bubble)
//   - REST -> SWIM when displacement over the last EXIT_WIN_MS exceeds
//     BUBBLE_M, OR the old fallback fires (MOVE_ONSET_MS of strong motion)
class AutoDetector {
    static const BUBBLE_M = 1.5;        // rest bubble radius, hardcoded (m)
    static const EXIT_WIN_MS = 3000;    // "leaving the area" check window (3 s: a fidget swing nets < 0.6 m over 3 s, a push-off covers > 1.5 m in ~1 s)
    static const MOVE_ONSET_MS = 5000;  // fallback: sustained strong motion
    static const MOTION_FACTOR = 4;
    // Slow leak (tau = 20 s): bounds residual drift but lets a glide's
    // velocity survive the window so a glide never looks like rest. At true
    // rest the attitude path gives a_lin ~ 0 and ZUPT zeroes v anyway.
    static const LEAK_PER_SEC = 0.05;   // velocity leak against drift (1/s)
    static const MAX_SPEED = 5.0;       // m/s, beyond = glitch, reset velocity
    static const ATT_GYRO_DEGS = 1.0;   // mean |gyro| below this = device still
    static const MAX_ENTRIES = 40;      // position history cap (~1 entry/s)
    static const G = 9.81;
    static const ATT_ALPHA = 0.05;      // accel correction gain per sample
    // The accel-derived tilt is only trusted when the batch is quiet AND the
    // accel magnitude is ~g. A steady brake/push barely changes |a| (quadratic
    // effect) but tilts the accel vector; trusting it then corrupts the
    // attitude and creates phantom velocity. The equivalence principle means
    // steady horizontal accel is undetectable - only the gyro keeps attitude
    // honest during motion.
    static const ATT_TRUST_MPS2 = 0.02; // max mean ||a|-g| to trust accel tilt

    var sampleRate = 10;
    var thresholdMG = 50;
    var windowMs = 10000;               // sliding window = rest delay setting

    // Motion metric state (EMA gravity high-pass).
    var gx as Float = 0.0;
    var gy as Float = 0.0;
    var gz as Float = 0.0;
    var gravityInit = false;
    var lastMeanMG as Float = 0.0;

    // Complementary-filter attitude (gyro path). Yaw is not tracked.
    var rollF as Float = 0.0;
    var pitchF as Float = 0.0;
    var attInit = false;

    // Dead-reckoned position/velocity (m, m/s).
    var vx as Float = 0.0;
    var vy as Float = 0.0;
    var vz as Float = 0.0;
    var px as Float = 0.0;
    var py as Float = 0.0;
    var pz as Float = 0.0;

    var moveMs = 0;                     // strong-motion credit (exit fallback)
    var detMs = 0;                      // total ingested time
    var lastClearMs = 0;                // position buffer cleared at this time
    var lastMovedMs = 0;                // last entry that left the bubble area
    var hasMoved = false;               // any real movement since phase start
    var exitCredMs = 0;                 // sustained over-bubble displacement

    // Position history, one entry per batch: tArr/xArr/yArr/zArr + strong flag.
    var tArr as Lang.Array = [];
    var xArr as Lang.Array = [];
    var yArr as Lang.Array = [];
    var zArr as Lang.Array = [];
    var sArr as Lang.Array = [];

    function initialize(rate as Lang.Number, thresh as Lang.Number) {
        sampleRate = rate;
        thresholdMG = thresh;
    }

    function reset() as Void {
        gx = 0.0; gy = 0.0; gz = 0.0;
        gravityInit = false;
        lastMeanMG = 0.0;
        rollF = 0.0; pitchF = 0.0;
        attInit = false;
        vx = 0.0; vy = 0.0; vz = 0.0;
        px = 0.0; py = 0.0; pz = 0.0;
        moveMs = 0;
        detMs = 0;
        lastClearMs = 0;
        lastMovedMs = 0;
        hasMoved = false;
        exitCredMs = 0;
        tArr = []; xArr = []; yArr = []; zArr = []; sArr = [];
    }

    // Called on every phase change: fresh motion credit and a fresh position
    // window, so leftover state can never re-trigger a transition.
    function clearWindow() as Void {
        tArr = []; xArr = []; yArr = []; zArr = []; sArr = [];
        lastClearMs = detMs;
        lastMovedMs = detMs;
        hasMoved = false;
        exitCredMs = 0;
        moveMs = 0;
    }

    // Absolute value without Toybox.Math.abs (see ingest).
    static function absVal(v) {
        return v < 0 ? -v : v;
    }

    static function dist3(ax, ay, az, bx, by, bz) as Float {
        var dx = bx - ax;
        var dy = by - ay;
        var dz = bz - az;
        return Math.sqrt(dx * dx + dy * dy + dz * dz);
    }

    // Wrap an angle difference to [-pi, pi].
    static function wrapPi(d as Float) as Float {
        while (d > 3.14159265) { d -= 6.2831853; }
        while (d < -3.14159265) { d += 6.2831853; }
        return d;
    }

    // Feed one batch of samples. Arrays are milli-G for accel, deg/s for gyro,
    // degrees for pitch/roll; all optional except the accel axes. Params are
    // intentionally untyped: the platform may deliver Array<Float> or
    // Array<Number> and a declared type mismatch throws at runtime on
    // hardware. Returns true if the batch is "strong" motion.
    function ingest(xA, yA, zA, gxA, gyA, gzA, pitchA, rollA) as Lang.Boolean {
        if (xA == null || yA == null || zA == null) {
            return false;
        }
        var n = xA.size() as Lang.Number;
        if (n <= 0) {
            return false;
        }
        var useGyro = gxA != null && gyA != null &&
            (gxA.size() as Lang.Number) == n && (gyA.size() as Lang.Number) == n;
        var useAtt = !useGyro && pitchA != null && rollA != null &&
            (pitchA.size() as Lang.Number) == n && (rollA.size() as Lang.Number) == n;
        var dtSec = 1.0 / sampleRate;
        // Pass 1: motion metric (EMA gravity high-pass) + cache sensor accel.
        var acc = 0.0;
        var amagDev = 0.0;
        var gyroMag = 0.0;
        var sxA = [];
        var syA = [];
        var szA = [];
        for (var i = 0; i < n; i++) {
            var x = xA[i] as Float;
            var y = yA[i] as Float;
            var z = zA[i] as Float;
            if (!gravityInit) {
                gx = x; gy = y; gz = z;
                gravityInit = true;
            } else {
                gx = gx * 9 / 10 + x / 10;
                gy = gy * 9 / 10 + y / 10;
                gz = gz * 9 / 10 + z / 10;
            }
            // Math.abs is @since CIQ 6.0.3 and is NOT reliably present in
            // older device runtimes (hard "Symbol Not Found" VM abort on a
            // FR255 with CIQ 6.0.4 / FW 29.52 - it cannot be caught).
            // A plain conditional works on every firmware.
            acc += AutoDetector.absVal(x - gx) + AutoDetector.absVal(y - gy) + AutoDetector.absVal(z - gz);
            var sx = x / 1000 * AutoDetector.G;
            var sy = y / 1000 * AutoDetector.G;
            var sz = z / 1000 * AutoDetector.G;
            sxA.add(sx);
            syA.add(sy);
            szA.add(sz);
            amagDev += AutoDetector.absVal(Math.sqrt(sx * sx + sy * sy + sz * sz) - AutoDetector.G);
            if (useGyro) {
                gyroMag += AutoDetector.absVal(gxA[i] as Float) + AutoDetector.absVal(gyA[i] as Float);
            }
        }
        var meanMG = acc / n;
        lastMeanMG = meanMG;
        // Pass 2: attitude + integration. Continuous complementary filter:
        // the accel-derived tilt always corrects the gyro attitude, with full
        // gain on quiet batches and a small gain otherwise. Correcting ONLY
        // on quiet batches samples the correction at motion troughs where the
        // accel vector is tilted, which biased the attitude and created
        // phantom velocity; correcting continuously keeps the error bounded.
        // The gain is kept small during motion so kicks (which tilt the accel
        // vector by up to ~15 deg) cannot drag the attitude away.
        var trustAcc = (amagDev / n) < 0.5 &&
            (!useGyro || (gyroMag / n) < 5.0);
        // Full correction gain except during strong motion: fidget sits in
        // the middle zone, and correcting only on fully-quiet batches samples
        // the correction at motion troughs and biases the attitude.
        var alphaEff = meanMG >= thresholdMG * AutoDetector.MOTION_FACTOR ? AutoDetector.ATT_ALPHA / 5 : AutoDetector.ATT_ALPHA;
        for (var i = 0; i < n; i++) {
            var sx = sxA[i] as Float;
            var sy = syA[i] as Float;
            var sz = szA[i] as Float;
            // Linear acceleration in m/s^2.
            var ax = 0.0;
            var ay = 0.0;
            var az = 0.0;
            if (useGyro) {
                if (!attInit) {
                    rollF = Math.atan2(sy, sz);
                    pitchF = Math.atan2(-sx, Math.sqrt(sy * sy + sz * sz));
                    attInit = true;
                } else {
                    rollF += (gxA[i] as Float) * 0.0174533 * dtSec;
                    pitchF += (gyA[i] as Float) * 0.0174533 * dtSec;
                }
                if (trustAcc) {
                    var accRoll = Math.atan2(sy, sz);
                    var accPitch = Math.atan2(-sx, Math.sqrt(sy * sy + sz * sz));
                    rollF += alphaEff * AutoDetector.wrapPi(accRoll - rollF);
                    pitchF += alphaEff * AutoDetector.wrapPi(accPitch - pitchF);
                }
                var cp = Math.cos(pitchF);
                var sp = Math.sin(pitchF);
                var cr = Math.cos(rollF);
                var sr = Math.sin(rollF);
                // body -> world with yaw = 0: world = Ry(pitch) * Rx(roll) * body
                ax = cp * sx + sp * sr * sy + sp * cr * sz;
                ay = cr * sy - sr * sz;
                az = -sp * sx + cp * sr * sy + cp * cr * sz - AutoDetector.G;
            } else if (useAtt) {
                var pitch = (pitchA[i] as Float) * 0.0174533;
                var roll = (rollA[i] as Float) * 0.0174533;
                var cp2 = Math.cos(pitch);
                var sp2 = Math.sin(pitch);
                var cr2 = Math.cos(roll);
                var sr2 = Math.sin(roll);
                ax = cp2 * sx + sp2 * sr2 * sy + sp2 * cr2 * sz;
                ay = cr2 * sy - sr2 * sz;
                az = -sp2 * sx + cp2 * sr2 * sy + cp2 * cr2 * sz - AutoDetector.G;
            } else {
                ax = (xA[i] as Float - gx) / 1000 * AutoDetector.G;
                ay = (yA[i] as Float - gy) / 1000 * AutoDetector.G;
                az = (zA[i] as Float - gz) / 1000 * AutoDetector.G;
            }
            vx += ax * dtSec;
            vy += ay * dtSec;
            vz += az * dtSec;
            px += vx * dtSec;
            py += vy * dtSec;
            pz += vz * dtSec;
        }
        var dtMs = n * 1000 / sampleRate;
        detMs += dtMs;
        // Drift guards: ZUPT zeroes the VELOCITY on every quiet batch (any
        // velocity left there is phantom drift), velocity leak, speed clamp.
        // Position still integrates on quiet batches: a very slow 0.5 m/s
        // length is mostly "quiet" between gentle kicks, and freezing the
        // position there made slow swimming look like rest. With the attitude
        // corrected at full gain outside strong motion, the phantom velocity
        // that ZUPT removes is small, so integrating position is safe.
        var speed = Math.sqrt(vx * vx + vy * vy + vz * vz);
        if (meanMG <= thresholdMG) {
            vx = 0.0; vy = 0.0; vz = 0.0;
            speed = 0.0;
        }
        var leak = 1 - AutoDetector.LEAK_PER_SEC * dtMs / 1000;
        if (leak < 0) { leak = 0; }
        vx *= leak; vy *= leak; vz *= leak;
        if (speed > AutoDetector.MAX_SPEED) {
            vx = 0.0; vy = 0.0; vz = 0.0;
        }
        // Strong-motion credit (fallback exit), same leak semantics as before.
        if (meanMG >= thresholdMG * AutoDetector.MOTION_FACTOR) {
            moveMs += dtMs;
        } else if (meanMG <= thresholdMG) {
            moveMs = moveMs > dtMs ? moveMs - dtMs : 0;
        } else {
            moveMs = moveMs > dtMs / 2 ? moveMs - dtMs / 2 : 0;
        }
        // Record one position entry per batch, then prune old entries.
        var strong = meanMG >= thresholdMG * AutoDetector.MOTION_FACTOR ? 1 : 0;
        // An entry counts as "moved" when it is strong motion or jumped more
        // than 0.3 m since the previous entry (~0.3 m/s - even a very slow
        // 0.5 m/s length must latch hasMoved); wall fidget can briefly reach
        // that too, which is fine: hasMoved only gates the very first rest
        // before any real swimming.
        var moved = strong == 1;
        if (!moved && tArr.size() >= 1) {
            var nPrev = tArr.size() - 1;
            if (AutoDetector.dist3(px, py, pz, xArr[nPrev], yArr[nPrev], zArr[nPrev]) > 0.3) {
                moved = true;
            }
        }
        if (moved) {
            lastMovedMs = detMs;
            hasMoved = true;
        }
        tArr.add(detMs);
        xArr.add(px);
        yArr.add(py);
        zArr.add(pz);
        sArr.add(strong);
        var keepMs = windowMs + AutoDetector.EXIT_WIN_MS + 1500;
        while (tArr.size() > 0 && (tArr[0] as Lang.Number) < detMs - keepMs) {
            var t0 = tArr[0];
            tArr.remove(t0); xArr.remove(xArr[0]); yArr.remove(yArr[0]);
            zArr.remove(zArr[0]); sArr.remove(sArr[0]);
        }
        while (tArr.size() > AutoDetector.MAX_ENTRIES) {
            var t1 = tArr[0];
            tArr.remove(t1); xArr.remove(xArr[0]); yArr.remove(yArr[0]);
            zArr.remove(zArr[0]); sArr.remove(sArr[0]);
        }
        // Exit needs the over-bubble displacement to persist (2 s): a fidget
        // swing inflates the exit window for ~1 s only, a push-off is
        // monotonic and stays over the bubble.
        if (exitDispM() > AutoDetector.BUBBLE_M) {
            exitCredMs += dtMs;
        } else {
            exitCredMs = exitCredMs > 2 * dtMs ? exitCredMs - 2 * dtMs : 0;
        }
        return strong == 1;
    }

    // True when the swimmer has stayed out of the bubble for 2 s (REST -> SWIM).
    function exitTriggered() as Lang.Boolean {
        return exitCredMs >= 2000;
    }

    // Milliseconds of position data since the last phase change.
    function bufferMs() as Lang.Number {
        return detMs - lastClearMs;
    }

    // How long ago the swimmer last actually left the bubble area: this is
    // the true rest start, used to backdate the rest clock at detection.
    function backdateMs() as Lang.Number {
        var bd = detMs - lastMovedMs;
        return bd > 0 ? bd : 0;
    }

    function historyFull() as Lang.Boolean {
        return bufferMs() >= windowMs;
    }

    // Diameter (max pairwise distance, m) of the positions inside the window.
    function windowSpanM() as Float {
        var from = detMs - windowMs;
        var xs = [];
        var ys = [];
        var zs = [];
        for (var i = 0; i < tArr.size(); i++) {
            if ((tArr[i] as Lang.Number) >= from) {
                xs.add(xArr[i]); ys.add(yArr[i]); zs.add(zArr[i]);
            }
        }
        var best = 0.0;
        for (var a = 0; a < xs.size(); a++) {
            for (var b = a + 1; b < xs.size(); b++) {
                var d = AutoDetector.dist3(xs[a], ys[a], zs[a], xs[b], ys[b], zs[b]);
                if (d > best) { best = d; }
            }
        }
        return best;
    }

    function strongInWindow() as Lang.Boolean {
        var from = detMs - windowMs;
        for (var i = 0; i < tArr.size(); i++) {
            if ((tArr[i] as Lang.Number) >= from && (sArr[i] as Lang.Number) == 1) {
                return true;
            }
        }
        return false;
    }

    // True when the whole sliding window sits inside the bubble with no
    // strong-motion second: rest can be declared (SWIM -> REST). hasMoved
    // guards the session start: standing at the wall right after START must
    // not count as rest before the first dive.
    function inBubble() as Lang.Boolean {
        return hasMoved && historyFull() && windowSpanM() < AutoDetector.BUBBLE_M && !strongInWindow();
    }

    // Displacement (m) between the newest position and the oldest one still
    // inside the exit window: > BUBBLE_M means the swimmer left the area.
    function exitDispM() as Float {
        if (bufferMs() < AutoDetector.EXIT_WIN_MS || tArr.size() < 2) {
            return 0.0;
        }
        var from = detMs - AutoDetector.EXIT_WIN_MS;
        var i0 = -1;
        for (var i = 0; i < tArr.size(); i++) {
            if ((tArr[i] as Lang.Number) >= from) { i0 = i; break; }
        }
        if (i0 < 0) {
            return 0.0;
        }
        var n = tArr.size() - 1;
        return AutoDetector.dist3(xArr[i0], yArr[i0], zArr[i0], xArr[n], yArr[n], zArr[n]);
    }

    // Debug overlay values.
    function posMagM() as Float {
        return Math.sqrt(px * px + py * py + pz * pz);
    }

    function speedMps() as Float {
        return Math.sqrt(vx * vx + vy * vy + vz * vz);
    }
}
