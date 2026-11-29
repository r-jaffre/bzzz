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
    // Physical 40 s loop with continuous velocity (a position jump at the
    // cycle wrap is fine - only velocity continuity matters for the IMU):
    //   0-3 s    stand at x=5
    //   3-5 s    push-off, a=+0.8
    //   5-14 s   swim 6.6 -> ~21 m, cruise 1.6 m/s with kick oscillation
    //   14-15 s  brake into the wall, a=-1.6
    //   15-35 s  rest at x=21.8, arm fidget +/-0.28 m, slow wrist roll
    //   35-37 s  push-off back, a=-2.0
    //   37-39 s  brake, a=+2.0 (v back to 0)
    //   39-40 s  stand
    static function world(t) {
        var c = t - Math.floor(t / 40) * 40;
        if (c < 3) {
            return [5.0, 0.0, 0.0];
        }
        if (c < 5) {
            var u = c - 3;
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
            return [21.8 + 0.2 * Math.sin(1.3 * c) + 0.08 * Math.sin(3.1 * c + 1),
                    0.2 * 1.3 * Math.cos(1.3 * c) + 0.08 * 3.1 * Math.cos(3.1 * c + 1),
                    -0.2 * 1.69 * Math.sin(1.3 * c) - 0.08 * 9.61 * Math.sin(3.1 * c + 1)];
        }
        if (c < 37) {
            var u4 = c - 35;
            return [21.8 - 1.0 * u4 * u4, -2.0 * u4, -2.0];
        }
        if (c < 39) {
            var u5 = c - 37;
            return [17.8 - 4.0 * u5 + 1.0 * u5 * u5, -4.0 + 2.0 * u5, 2.0];
        }
        return [13.8, 0.0, 0.0];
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
