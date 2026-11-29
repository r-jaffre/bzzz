import Toybox.Lang;
import Toybox.Math;

// Rest detector based on RELATIVE POSITION ("the bubble"), not just stillness.
//
// Position comes from double-integrating linear acceleration. When the sensor
// stack provides per-sample pitch/roll (AccelerometerData with includePitch /
// includeRoll), the accelerometer is rotated into the world frame and gravity
// is subtracted, so wrist rotation at the wall does NOT inject fake motion
// (yaw is unobservable from accel alone, but every metric below is a distance,
// which is rotation-invariant, so yaw is irrelevant). Without pitch/roll we
// fall back to the EMA-gravity high-pass and integrate 3D.
//
// Drift guards: ZUPT (velocity zeroed on every "quiet" batch), a velocity leak
// (LEAK_PER_SEC), and a sanity clamp on speed.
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
    static const EXIT_WIN_MS = 2000;    // "leaving the area" check window
    static const MOVE_ONSET_MS = 5000;  // fallback: sustained strong motion
    static const MOTION_FACTOR = 4;
    // Slow leak (tau = 20 s): fast enough to bound residual drift, slow
    // enough that a glide's velocity survives the window and registers as
    // displacement (a glide must never look like rest). At true rest the
    // attitude path is self-consistent (a_lin ~ 0) and ZUPT zeroes v anyway.
    static const LEAK_PER_SEC = 0.05;   // velocity leak against drift (1/s)
    static const MAX_SPEED = 5.0;       // m/s, beyond = glitch, reset velocity
    // ZUPT (zero velocity on a quiet batch) only when already slow: a glide
    // is quiet too, but at 0.5+ m/s its velocity must survive so the bubble
    // sees the displacement and a glide never counts as rest.
    static const ZUPT_SPEED = 0.5;      // m/s: below = true rest, above = glide
    static const MAX_ENTRIES = 40;      // position history cap (~1 entry/s)
    static const G = 9.81;

    var sampleRate = 10;
    var thresholdMG = 50;
    var windowMs = 10000;               // sliding window = rest delay setting

    // Motion metric state (EMA gravity high-pass).
    var gx as Float = 0.0;
    var gy as Float = 0.0;
    var gz as Float = 0.0;
    var gravityInit = false;
    var lastMeanMG as Float = 0.0;

    // Dead-reckoned position/velocity (m, m/s). With pitch/roll only the
    // horizontal plane is meaningful; pz stays ~0 because gravity is removed.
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
        vx = 0.0; vy = 0.0; vz = 0.0;
        px = 0.0; py = 0.0; pz = 0.0;
        moveMs = 0;
        detMs = 0;
        lastClearMs = 0;
        lastMovedMs = 0;
        tArr = []; xArr = []; yArr = []; zArr = []; sArr = [];
    }

    // Called on every phase change: fresh motion credit and a fresh position
    // window, so leftover state can never re-trigger a transition.
    function clearWindow() as Void {
        tArr = []; xArr = []; yArr = []; zArr = []; sArr = [];
        lastClearMs = detMs;
        lastMovedMs = detMs;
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

    // Feed one batch of accelerometer samples (milli-G arrays). pitchArr /
    // rollArr (degrees) may be null: then the EMA high-pass fallback is used.
    // Params are intentionally untyped: the platform may deliver
    // Array<Float> or Array<Number> and a declared type mismatch throws at
    // runtime on hardware. Returns true if the batch is "strong" motion.
    function ingest(xA, yA, zA, pitchA, rollA) as Lang.Boolean {
        if (xA == null || yA == null || zA == null) {
            return false;
        }
        var n = xA.size() as Lang.Number;
        if (n <= 0) {
            return false;
        }
        var useAtt = pitchA != null && rollA != null &&
            (pitchA.size() as Lang.Number) == n && (rollA.size() as Lang.Number) == n;
        var acc = 0.0;
        var dtSec = 1.0 / sampleRate;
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
            // Linear acceleration in m/s^2.
            var ax = 0.0;
            var ay = 0.0;
            var az = 0.0;
            if (useAtt) {
                var pitch = (pitchA[i] as Float) * 0.0174533;
                var roll = (rollA[i] as Float) * 0.0174533;
                var cp = Math.cos(pitch);
                var sp = Math.sin(pitch);
                var cr = Math.cos(roll);
                var sr = Math.sin(roll);
                var sx = x / 1000 * AutoDetector.G;
                var sy = y / 1000 * AutoDetector.G;
                var sz = z / 1000 * AutoDetector.G;
                // body -> world with yaw = 0: world = Ry(pitch) * Rx(roll) * body
                ax = cp * sx + sp * sr * sy + sp * cr * sz;
                ay = cr * sy - sr * sz;
                az = -sp * sx + cp * sr * sy + cp * cr * sz - AutoDetector.G;
            } else {
                ax = (x - gx) / 1000 * AutoDetector.G;
                ay = (y - gy) / 1000 * AutoDetector.G;
                az = (z - gz) / 1000 * AutoDetector.G;
            }
            vx += ax * dtSec;
            vy += ay * dtSec;
            vz += az * dtSec;
            px += vx * dtSec;
            py += vy * dtSec;
            pz += vz * dtSec;
        }
        var meanMG = acc / n;
        lastMeanMG = meanMG;
        var dtMs = n * 1000 / sampleRate;
        detMs += dtMs;
        // Drift guards: ZUPT on quiet batches that are already slow, velocity
        // leak, speed clamp.
        var speed = Math.sqrt(vx * vx + vy * vy + vz * vz);
        if (meanMG <= thresholdMG && speed < AutoDetector.ZUPT_SPEED) {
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
        // than 1 m since the previous entry (push-off); wall fidget stays
        // well under that, so it does not reset the backdate anchor.
        var moved = strong == 1;
        if (!moved && tArr.size() >= 1) {
            var nPrev = tArr.size() - 1;
            if (AutoDetector.dist3(px, py, pz, xArr[nPrev], yArr[nPrev], zArr[nPrev]) > 1.0) {
                moved = true;
            }
        }
        if (moved) {
            lastMovedMs = detMs;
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
        return strong == 1;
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
    // strong-motion second: rest can be declared (SWIM -> REST).
    function inBubble() as Lang.Boolean {
        return historyFull() && windowSpanM() < AutoDetector.BUBBLE_M && !strongInWindow();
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
