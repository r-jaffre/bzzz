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

    // World position/velocity/acceleration along the pool at time t (s).
    // Physical 40 s loop: stand at the wall, push off, swim with kicks,
    // rest at the far wall while fidgeting, push off back.
    //   0-3 s    stand at x=5
    //   3-15 s   swim 5 -> ~20.5 m, cruise 1.3 m/s with kick oscillation
    //   15-35 s  rest at the wall, arm fidget +/-0.35 m, slow wrist roll
    //   35-40 s  push-off back toward 0
    static function world(t) {
        var c = t - Math.floor(t / 40) * 40;
        if (c < 3) {
            return [5.0, 0.0, 0.0];
        }
        if (c < 15) {
            var u = c - 3;
            var w = 2 * Math.PI * 0.7;
            return [5 + 1.3 * u + 0.15 * Math.sin(w * u),
                    1.3 + 0.15 * w * Math.cos(w * u),
                    -0.15 * w * w * Math.sin(w * u)];
        }
        if (c < 35) {
            return [20.5 + 0.2 * Math.sin(1.3 * c) + 0.08 * Math.sin(3.1 * c + 1),
                    0.2 * 1.3 * Math.cos(1.3 * c) + 0.08 * 3.1 * Math.cos(3.1 * c + 1),
                    -0.2 * 1.69 * Math.sin(1.3 * c) - 0.08 * 9.61 * Math.sin(3.1 * c + 1)];
        }
        var u2 = c - 35;
        var p = 20.5 - (1.1 * u2 * u2 + 0.9 * u2);
        if (p < 0) { p = 0; }
        var a = p > 0 ? -2.2 : 0.0;
        return [p, p > 0 ? -(2.2 * u2 + 0.9) : 0.0, a];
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
            gxA.add(o[2]);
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
