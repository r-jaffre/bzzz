import Toybox.Lang;
import Toybox.Math;

// Scripted fake sensor data for the simulator (settings -> Simulate: On).
// Generates one batch of `rate` samples per call, exactly in the shape
// registerSensorDataListener delivers: accelerometer in milli-G, gyroscope in
// deg/s, plus the accel-derived pitch/roll arrays (what the sensor stack
// provides with includePitch/includeRoll).
//
// Scenario (40 s loop, pool wall at x=25):
//   0-12 s   swim 7 -> 25 m, cruise 1.3 m/s with kick oscillation
//   12-32 s  rest at the wall, arm fidget +/-0.35 m, slow wrist roll +/-8 deg
//   32-40 s  push-off back toward 0
// The device orientation is pitch 30 deg, roll -10 deg (plus the wrist roll
// while resting), so the gyro path of the detector is exercised too.
class SimSensor {
    static const G = 9.81;
    static const PITCH0 = 30.0;   // deg
    static const ROLL0 = -10.0;   // deg

    // Scenario selector: 0 = fast 40 s pool loop, 1 = slow 25 m length
    // (~50 s at 0.5 m/s, 70 s loop), 2 = mid-pool rest (50 s loop),
    // 3 = turns: 2 s wall touch per length, rest only at the end (40 s loop).
    static var scenario = 0;
    static var kickAmp = 1.0;     // m/s^2 kick oscillation amplitude
    static var gyroBias = 0.0;    // deg/s added to gyro x (hardware bias emulation)

    static function fidget(c) {
        return [0.2 * Math.sin(1.3 * c) + 0.08 * Math.sin(3.1 * c + 1),
                0.2 * 1.3 * Math.cos(1.3 * c) + 0.08 * 3.1 * Math.cos(3.1 * c + 1),
                -0.2 * 1.69 * Math.sin(1.3 * c) - 0.08 * 9.61 * Math.sin(3.1 * c + 1)];
    }

    // Pulsed push-off segment starting at p0 with mean accel a0, plus a
    // kick oscillation (real push-offs are never perfectly smooth; a pure DC
    // accel is invisible to the high-pass motion metric).
    // Returns [p, v, a] at u seconds into the segment.
    static function pushSeg(p0, a0, u) {
        var f = 2.0;
        var amp = 2.5;
        var w = 2 * Math.PI * f;
        var a = a0 + amp * Math.sin(w * u);
        var v = a0 * u - amp / w * (Math.cos(w * u) - 1);
        var pp = p0 + a0 * u * u / 2 + amp / w * u - amp / (w * w) * Math.sin(w * u);
        return [pp, v, a];
    }

    // World position/velocity/acceleration along the pool at time t (s).
    // All loops keep velocity continuous (a position jump at the cycle wrap
    // is fine - only velocity continuity matters for the IMU).
    static function world(t) {
        var c;
        var u;
        if (SimSensor.scenario == 1) {
            // slow 25 m in ~50 s: 70 s loop
            c = t - Math.floor(t / 70) * 70;
            if (c < 5) { return [2.0, 0.0, 0.0]; }
            if (c < 55) {
                u = c - 5;
                var w = 2 * Math.PI * 0.5;
                return [2 + 0.5 * u + 0.1 * Math.sin(w * u),
                        0.5 + 0.1 * w * Math.cos(w * u),
                        -0.1 * w * w * SimSensor.kickAmp * Math.sin(w * u)];
            }
            if (c < 57) {
                u = c - 55;
                return [27 + 0.5 * u - 0.125 * u * u, 0.5 - 0.25 * u, -0.25];
            }
            if (c < 67) {
                var f = SimSensor.fidget(c);
                return [27.6 + f[0], f[1], f[2]];
            }
            if (c < 69) {
                return SimSensor.pushSeg(27.6, -1.5, c - 67);
            }
            var ps = SimSensor.pushSeg(27.6, -1.5, 2.0);
            return [ps[0], 0.0, 0.0];
        }
        if (SimSensor.scenario == 2) {
            // mid-pool rest: 50 s loop, stop and rest at x=15.5 (no wall)
            c = t - Math.floor(t / 50) * 50;
            if (c < 3) { return [2.0, 0.0, 0.0]; }
            if (c < 5) { u = c - 3; return [2 + 0.4 * u * u, 0.8 * u, 0.8]; }
            if (c < 20) {
                u = c - 5;
                var w2 = 2 * Math.PI * 0.7;
                return [2 + 0.93 * u + 0.15 * Math.sin(w2 * u),
                        0.93 + 0.15 * w2 * Math.cos(w2 * u),
                        -0.15 * w2 * w2 * Math.sin(w2 * u)];
            }
            if (c < 22) { u = c - 20; return [15.9 + 0.93 * u - 0.47 * u * u, 0.93 - 0.93 * u, -0.93]; }
            if (c < 42) {
                var f2 = SimSensor.fidget(c);
                return [15.5 + f2[0], f2[1], f2[2]];
            }
            if (c < 44) {
                return SimSensor.pushSeg(15.5, -1.5, c - 42);
            }
            var ps2 = SimSensor.pushSeg(15.5, -1.5, 2.0);
            return [ps2[0], 0.0, 0.0];
        }
        if (SimSensor.scenario == 3) {
            // turns: 40 s loop, 2 s wall touch at c=15-17 (never a rest), rest at end
            c = t - Math.floor(t / 40) * 40;
            if (c < 3) { return [5.0, 0.0, 0.0]; }
            if (c < 5) { u = c - 3; return [5 + 0.4 * u * u, 0.8 * u, 0.8]; }
            if (c < 15) {
                u = c - 5;
                var w3 = 2 * Math.PI * 0.7;
                return [6.6 + 1.6 * u + 0.15 * Math.sin(w3 * u),
                        1.6 + 0.15 * w3 * Math.cos(w3 * u),
                        -0.15 * w3 * w3 * Math.sin(w3 * u)];
            }
            if (c < 16) { u = c - 15; return [21 + 1.6 * u - 0.8 * u * u, 1.6 - 1.6 * u, -1.6]; }
            if (c < 18) {
                var f3 = SimSensor.fidget(c);
                return [21.8 + f3[0], f3[1], f3[2]];
            }
            if (c < 20) { return SimSensor.pushSeg(21.8, -2.0, c - 18); }
            if (c < 30) {
                u = c - 20;
                var w4 = 2 * Math.PI * 0.7;
                return [17.8 - 1.6 * u - 0.15 * Math.sin(w4 * u),
                        -1.6 - 0.15 * w4 * Math.cos(w4 * u),
                        0.15 * w4 * w4 * Math.sin(w4 * u)];
            }
            if (c < 31) { u = c - 30; return [1.8 - 1.6 * u + 0.8 * u * u, -1.6 + 1.6 * u, 1.6]; }
            var f4 = SimSensor.fidget(c);
            return [1.0 + f4[0], f4[1], f4[2]];
        }
        if (SimSensor.scenario == 5) {
            // 40 s loop: stand 0-10, vigorous in-place arm shake 10-16
            // (oscillating accel, NO translation), stand 16-40.
            c = t - Math.floor(t / 40) * 40;
            if (c >= 10 && c < 16) {
                var u9 = c - 10;
                var w9 = 2 * Math.PI * 3;
                return [5.0, 0.0, 3.0 * Math.sin(w9 * u9)]; // pure shaking, no displacement
            }
            var f5 = SimSensor.fidget(t);
            return [5.0 + f5[0] * 0.3, f5[1] * 0.3, f5[2] * 0.3];
        }
        if (SimSensor.scenario == 4) {
            // pure standstill (user presses START and waits at the wall)
            var f9 = SimSensor.fidget(t);
            return [5.0 + f9[0] * 0.3, f9[1] * 0.3, f9[2] * 0.3];
        }
        // scenario 0: fast 40 s pool loop (original)
        c = t - Math.floor(t / 40) * 40;
        if (c < 3) {
            return [5.0, 0.0, 0.0];
        }
        if (c < 5) {
            u = c - 3;
            return [5 + 0.4 * u * u, 0.8 * u, 0.8];
        }
        if (c < 14) {
            var u2 = c - 5;
            var w = 2 * Math.PI * 0.7;
            return [6.6 + 1.6 * u2 + 0.15 * Math.sin(w * u2),
                    1.6 + 0.15 * w * Math.cos(w * u2),
                    -0.15 * w * w * Math.sin(w * u2)];
        }
        if (c < 15) {
            var u3 = c - 14;
            return [21 + 1.6 * u3 - 0.8 * u3 * u3, 1.6 - 1.6 * u3, -1.6];
        }
        if (c < 35) {
            var f = SimSensor.fidget(c);
            return [21.8 + f[0], f[1], f[2]];
        }
        if (c < 37) {
            return SimSensor.pushSeg(21.8, -2.0, c - 35);
        }
        if (c < 39) {
            var u5 = c - 37;
            var ps = SimSensor.pushSeg(21.8, -2.0, 2.0); // state at end of push
            var pp = ps[0];
            var vv = ps[1];
            return [pp + vv * u5 + 1.0 * u5 * u5, vv + 2.0 * u5, 2.0];
        }
        var ps0 = SimSensor.pushSeg(21.8, -2.0, 2.0);
        var ps1v = ps0[1] + 4.0;
        var ps1p = ps0[0] + ps0[1] * 2.0 + 2.0;
        return [ps1p, 0.0, 0.0];
    }

    // Device orientation at t: [pitchDeg, rollDeg, gyroXDegS, gyroYDegS].
    // The slow wrist roll runs continuously so the gyro path is exercised
    // without discontinuities.
    static function orient(t) {
        var c = t - Math.floor(t / 40) * 40;
        return [SimSensor.PITCH0,
                SimSensor.ROLL0 + 8.0 * Math.sin(0.5 * c),
                8.0 * 0.5 * Math.cos(0.5 * c),
                0.0];
    }

    // One batch of `rate` samples starting at t0 (seconds).
    // Returns {:x,:y,:z,:gx,:gy,:gz,:pitch,:roll} arrays.
    static function batch(t0 as Lang.Number, rate as Lang.Number) as Lang.Dictionary {
        var x = []; var y = []; var z = [];
        var gxA = []; var gyA = []; var gzA = [];
        var pitchA = []; var rollA = [];
        var dt = 1.0 / rate;
        for (var i = 0; i < rate; i++) {
            var t = t0 + i * dt;
            var w = SimSensor.world(t);
            var o = SimSensor.orient(t);
            var pitch = o[0] * 0.0174533;
            var roll = o[1] * 0.0174533;
            var cp = Math.cos(pitch);
            var sp = Math.sin(pitch);
            var cr = Math.cos(roll);
            var sr = Math.sin(roll);
            // world vector: linear accel + gravity
            var wx = w[2];
            var wy = 0.0;
            var wz = SimSensor.G;
            // world -> body: body = Rx(-roll) * Ry(-pitch) * world
            var x1 = cp * wx - sp * wz;
            var y1 = wy;
            var z1 = sp * wx + cp * wz;
            var sx = x1;
            var sy = cr * y1 + sr * z1;
            var sz = -sr * y1 + cr * z1;
            x.add(sx / SimSensor.G * 1000);
            y.add(sy / SimSensor.G * 1000);
            z.add(sz / SimSensor.G * 1000);
            gxA.add(o[2] + SimSensor.gyroBias);
            gyA.add(o[3]);
            gzA.add(0.0);
            // accel-derived attitude, like the sensor stack delivers it
            pitchA.add(Math.atan2(-sx, Math.sqrt(sy * sy + sz * sz)) / 0.0174533);
            rollA.add(Math.atan2(sy, sz) / 0.0174533);
        }
        return {:x => x, :y => y, :z => z, :gx => gxA, :gy => gyA, :gz => gzA,
                :pitch => pitchA, :roll => rollA};
    }
}
