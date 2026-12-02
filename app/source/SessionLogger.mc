import Toybox.Activity;
import Toybox.ActivityRecording;
import Toybox.FitContributor;
import Toybox.Lang;

// Best-effort FIT session logger: while the chrono runs, every accelerometer
// batch is written to a FIT activity file (roughly one record per second):
//   motion_mG  - the detector's exact input metric (mean high-passed |a|, mG)
//   motion_zone- 0 quiet / 1 middle / 2 strong (the 3-zone hysteresis)
//   phase      - 1 swim / 2 rest
// Every swim<->rest transition adds a LAP, so the exact detection moments
// are visible as lap boundaries in the file.
// After save the activity FIT lands on the watch under GARMIN/ACTIVITY (grab
// it over MTP) and can be converted to CSV with tools/fit2csv.py, so real
// pool sessions can be replayed against the detector offline.
//
// Logging is strictly best-effort: any failure disables it silently and the
// chrono keeps running untouched.
class SessionLogger {
    var session as ActivityRecording.Session or Null = null;
    var motionField as FitContributor.Field or Null = null;
    var zoneField as FitContributor.Field or Null = null;
    var phaseField as FitContributor.Field or Null = null;
    var failed = false;

    function isRecording() as Lang.Boolean {
        return session != null && session.isRecording();
    }

    function start(firstPhase as Lang.Number) as Void {
        if (failed || session != null) {
            return;
        }
        try {
            session = ActivityRecording.createSession({
                :name => "Bzzz",
                :sport => Activity.SPORT_GENERIC,
                :subSport => Activity.SUB_SPORT_GENERIC
            });
            motionField = session.createField("motion_mG", 1,
                FitContributor.DATA_TYPE_UINT16, { :units => "mG" });
            zoneField = session.createField("motion_zone", 2,
                FitContributor.DATA_TYPE_UINT8, { :units => "" });
            phaseField = session.createField("phase", 3,
                FitContributor.DATA_TYPE_UINT8, { :units => "" });
            session.start();
            markPhase(firstPhase);
        } catch (e) {
            // Never let FIT recording break the chrono.
            session = null;
            failed = true;
        }
    }

    // One accelerometer batch (~1 Hz): becomes the next FIT record.
    // meanMG is intentionally untyped: the detector computes it as a Float,
    // but the parameter may receive a Number too.
    function logBatch(meanMG, zone as Lang.Number, phaseNum as Lang.Number) as Void {
        if (failed || !isRecording()) {
            return;
        }
        try {
            motionField.setData(meanMG.toNumber());
            zoneField.setData(zone);
            phaseField.setData(phaseNum);
        } catch (e) {
            session = null;
            failed = true;
        }
    }

    // Swim<->rest transitions (and chrono start) become lap boundaries.
    function markPhase(phaseNum as Lang.Number) as Void {
        if (failed || !isRecording()) {
            return;
        }
        try {
            phaseField.setData(phaseNum);
        } catch (e) {
            session = null;
            failed = true;
            return;
        }
        // A refused lap (e.g. immediately after start) is not fatal.
        try {
            session.addLap();
        } catch (eLap) {
        }
    }

    // Chrono over (reset or leaving the view): stop and save the FIT file.
    // Idempotent: a second call does nothing.
    function finish() as Void {
        if (session == null) {
            return;
        }
        try {
            session.stop();
            session.save();
        } catch (e) {
        }
        session = null;
        motionField = null;
        zoneField = null;
        phaseField = null;
    }
}
