import SwingCore

extension CoachingEngine {
    public var drills: [Drill] { Drill.catalogue }
}

/// Everything the coach can suggest. Names identify drills in saved sessions, so rename with care.
extension Drill {
    static let catalogue: [Drill] = [
        countedTempo, brushThrough, sameSwingThree, lowAndSlow, flowingStart, pauseAtTop, humOneNote, speedLadder, clubRotation, freshStart,
        watchTheSpot, shadowTee, beltBuckle, wallTurn, stepThrough, heelPlant, pumpTwice, halfSpeedPath, windowCheck, headcoverLane,
        splitHands, toeCheck, holdFinish,
        waistHighRhythm, buttonsTogether, threeLengths, towelTarget, finishLow, feetTogether,
        metronomePutts, coinPendulum, listenForIt, puttingLadder, teeGate, forearmPutts,
    ]

    // MARK: Rhythm

    static let countedTempo = Drill(name: "Count it out", steps: [
        "Take a mid-length club and stand at address without a ball.",
        "Say \"one, two, three\" evenly as the club goes back, reaching the top on three.",
        "Say \"one\" as the club passes where the ball would be.",
        "Repeat five times, then hit three balls with the same count."],
        purpose: "Gives the backswing its full time", metric: .tempoRatio, strokes: [.full, .pitch])
    static let brushThrough = Drill(name: "Brush and go", steps: [
        "Without a ball, make a normal backswing and brush the grass on the way through.",
        "Listen for the club: the loudest sound should come at or after the ball position.",
        "Make five swings, each reaching a full, balanced finish.",
        "Hit three balls while listening for the same sound."],
        purpose: "Trains a committed swing through the ball", metric: .tempoRatio, strokes: [.full, .pitch])
    static let sameSwingThree = Drill(name: "Three the same", steps: [
        "Pick one club and one target.",
        "Start the app's metronome at your target tempo and make three swings to it without a ball.",
        "Hit three balls in a row without changing speed.",
        "If tempo on any of the three stands out, begin the set again."],
        purpose: "Trains the same timing on every swing", metric: .tempoRatio)
    static let lowAndSlow = Drill(name: "Low for a foot", steps: [
        "Place a tee about 30 cm behind the ball, just inside your target line.",
        "Start back so the clubhead brushes over the tee before it rises.",
        "Let your chest and arms move away together.",
        "Repeat eight times, hitting a ball on every second swing."],
        purpose: "Slows the first part of the backswing", metric: .backswingDuration, strokes: [.full, .pitch])
    static let flowingStart = Drill(name: "Rolling start", steps: [
        "Without a ball, hold the club a little past the ball position, toward the target.",
        "Swing back from there in one motion without stopping at the ball position.",
        "Continue to the top and swing through.",
        "Repeat five times, then keep that flow from a normal address."],
        purpose: "Keeps the backswing moving from the start", metric: .backswingDuration, strokes: [.full, .pitch, .chip])
    static let pauseAtTop = Drill(name: "Pause and go", steps: [
        "Swing to the top at half speed.",
        "Hold for a full second and feel the weight on your trail foot.",
        "Move your weight toward the target, then let your arms follow.",
        "Do five with the pause and five where you only imagine it."],
        purpose: "Smooths the change of direction", metric: .tempoRatio, strokes: [.full])
    static let humOneNote = Drill(name: "One long note", steps: [
        "Without a ball, hum a single steady note from takeaway to finish.",
        "Notice where the note gets louder or stops. That is where you are rushing.",
        "Swing again until the note stays level.",
        "Play five balls while humming quietly."],
        purpose: "Evens out effort through the stroke", metric: .tempoRatio)
    static let speedLadder = Drill(name: "Three-gear ladder", steps: [
        "Choose one club and hit three balls at about half effort.",
        "Hit three at about three quarters, with the same count from start to strike.",
        "Hit three at your normal effort, still with that count.",
        "Go back down the ladder and finish at half effort."],
        purpose: "Keeps rhythm the same as effort changes", metric: .tempoRatio, strokes: [.full])
    static let clubRotation = Drill(name: "Club swap", steps: [
        "Lay out a short, a middle and a long club.",
        "Hit one ball with each, using the same count every time.",
        "Repeat the round five times without hitting the same club twice in a row.",
        "Compare the tempo of the three clubs in the session."],
        purpose: "Carries one rhythm from club to club", metric: .tempoRatio, strokes: [.full])
    static let freshStart = Drill(name: "Step back, start again", steps: [
        "Split your balls into groups of five.",
        "After every ball, step back and take one slow breath before you set up again.",
        "After each group, put the club down for two minutes.",
        "End the session while the last group still feels like the first."],
        purpose: "Keeps late swings like early ones", metric: .peakWristAngularVelocity)

    // MARK: Head and hips

    static let watchTheSpot = Drill(name: "See the spot", steps: [
        "Put a coin or leaf where the ball would be.",
        "Make half swings and keep your eyes on it until your trail shoulder passes under your chin.",
        "Say what you saw before looking up.",
        "Build up to longer swings over ten repetitions."],
        purpose: "Quietens the head through impact", metric: .headPeakRotationAtImpact, strokes: [.full, .pitch, .chip])
    static let shadowTee = Drill(name: "Shadow on a tee", steps: [
        "With the sun or a lamp behind you, find the shadow of your head on the ground.",
        "Push a tee in, or lay a coin, at the edge of the shadow.",
        "Make slow swings and see how far the shadow moves before the club passes the ball position.",
        "Do ten, letting your head come up freely after that."],
        purpose: "Shows how much the head moves before impact", metric: .headPeakRotationAtImpact, strokes: [.full, .pitch, .chip])
    static let beltBuckle = Drill(name: "Turn the buckle", steps: [
        "Cross your arms over your chest and take your address posture.",
        "Turn until your belt buckle points well away from the target, with your trail knee softly bent.",
        "Turn back through until the buckle faces the target.",
        "Repeat ten times slowly, then swing a club with the same turn. Stop if anything hurts."],
        purpose: "Trains hip turn in both directions", metric: .hipTurnBackswing, strokes: [.full])
    static let wallTurn = Drill(name: "Back pockets to the wall", steps: [
        "At home, stand without a club with your back pockets a hand's width from a wall.",
        "Cross your arms and turn back until your trail pocket touches the wall.",
        "Turn through until the lead pocket touches it, keeping your belt level.",
        "Make ten slow turns, only as far as is comfortable."],
        purpose: "Trains a level turn instead of a slide", metric: .hipTurnBackswing, strokes: [.full])
    static let stepThrough = Drill(name: "Step into it", steps: [
        "Without a ball, stand with your feet together and the club at address.",
        "Swing back, and as the club nears the top step your lead foot toward the target.",
        "Let the step pull your hips around before your arms swing down.",
        "Repeat eight times, then hit balls from a normal stance with the same feeling."],
        purpose: "Starts the downswing from the ground", metric: .hipToWristLag, strokes: [.full])
    static let heelPlant = Drill(name: "Heel, then hands", steps: [
        "Without a ball, let your lead heel rise a little as you swing back slowly.",
        "Put the heel down while the club is still at the top.",
        "Swing through only after you feel the heel on the ground.",
        "Do six slow ones and then six at normal speed on level ground."],
        purpose: "Lets the hips move before the arms", metric: .hipToWristLag, strokes: [.full])
    static let pumpTwice = Drill(name: "Two rehearsals, one swing", steps: [
        "Without a ball, swing to the top and stop.",
        "Turn your hips a little toward the target and let your arms drop to hip height, then go back up.",
        "Do that once more, then swing all the way through.",
        "Repeat six times at an easy speed."],
        purpose: "Rehearses hips first, arms second", metric: .hipToWristLag, strokes: [.full, .pitch])

    // MARK: Plane and forearm

    static let halfSpeedPath = Drill(name: "Half-speed path", steps: [
        "Lay a spare club on the ground along your target line, clear of your swing.",
        "Make five half-speed swings, matching the same path back and through.",
        "Check that your hands finish at the same height each time.",
        "Add speed only while the path stays the same."],
        purpose: "Repeats one hand path", metric: .swingPlaneAngle, strokes: [.full, .pitch])
    static let windowCheck = Drill(name: "Window check", steps: [
        "At home, stand side-on to a dark window or mirror with room to move a club slowly.",
        "Move to where your lead arm is level with the ground and look at the angle of the shaft.",
        "Continue to the top, return, and stop at the same place on the way down.",
        "Do eight slow repetitions, aiming for the same picture each time."],
        purpose: "Makes the swing plane visible", metric: .swingPlaneAngle, strokes: [.full, .pitch])
    static let headcoverLane = Drill(name: "Soft lane", steps: [
        "Lay a rolled towel on the ground a hand's width outside the ball, along your target line.",
        "Lay a second one the same distance inside it, starting a club length behind the ball.",
        "Make slow swings that pass between the two without touching either.",
        "Hit six balls at half speed before going faster."],
        purpose: "Narrows the path through the ball", metric: .planeDeviation, strokes: [.full, .pitch])
    static let splitHands = Drill(name: "Hands apart", steps: [
        "Grip a short iron with a gap of about one hand between your hands.",
        "Without a ball, swing from hip height to hip height.",
        "Feel your trail forearm cross over the lead forearm after the ball position.",
        "Do ten slowly, then close the gap and hit five easy shots."],
        purpose: "Trains when the forearms roll", metric: .wristRotationAtImpact, strokes: [.full, .pitch])
    static let toeCheck = Drill(name: "Stop and look", steps: [
        "Swing back at half speed and stop with the shaft level with the ground.",
        "Look at the clubhead and at the back of your lead hand, and remember the picture.",
        "Swing through and stop where the shaft is level again. Look for the mirror image.",
        "Repeat eight times, then hit five balls without stopping."],
        purpose: "Matches forearm roll back and through", metric: .wristRotationBackswing, strokes: [.full, .pitch])
    static let holdFinish = Drill(name: "Finish for a photo", steps: [
        "Make a swing at three quarters of your normal effort.",
        "Hold the finish with your weight on the lead foot and count to three.",
        "If you wobble, make the next swing slower.",
        "Collect five steady finishes in a row, then add speed."],
        purpose: "Encourages a complete, balanced follow-through", metric: .followThroughRotation, strokes: [.full])

    // MARK: Pitching and chipping

    static let waistHighRhythm = Drill(name: "Waist to waist", steps: [
        "Swing a wedge back until your hands are waist high, and through to the same height.",
        "Say \"back\" and \"through\" as smoothly as you would push a swing.",
        "Make five without a ball, then five with one.",
        "Lengthen the swing a little only if the words stay even."],
        purpose: "Settles pitch rhythm", metric: .tempoRatio, strokes: [.pitch])
    static let buttonsTogether = Drill(name: "Buttons and grip", steps: [
        "Hold a wedge halfway down so the grip end points at your shirt buttons.",
        "Make small swings, turning your chest so the grip keeps pointing at the buttons.",
        "Do eight without a ball.",
        "Hold the club normally and hit eight short shots with the same turn."],
        purpose: "Moves chest and arms together on short shots", metric: .planeDeviation, strokes: [.pitch, .chip])
    static let threeLengths = Drill(name: "Small, medium, large", steps: [
        "Pick one wedge. Choose three lengths of backswing: knee, thigh and waist height.",
        "Hit three balls with each length, all with the same rhythm.",
        "Pace out where they finished and write the distances down.",
        "Mix the lengths and call the distance before each shot."],
        purpose: "Controls distance with length instead of effort", metric: .peakWristAngularVelocity, strokes: [.pitch, .chip])
    static let towelTarget = Drill(name: "Land it on the towel", steps: [
        "Lay a towel flat, five to fifteen steps away with nobody beyond it.",
        "Hit ten balls and count the ones that land on it.",
        "Do not chase the ball with your eyes until you hear it land.",
        "Move the towel two steps and start again."],
        purpose: "Repeats one pace for one distance", metric: .peakWristAngularVelocity, strokes: [.pitch, .chip])
    static let finishLow = Drill(name: "Through and wait", steps: [
        "Make a chip without a ball and keep the clubhead moving past the ball position.",
        "Stop when it has gone at least as far through as it went back.",
        "Hold still for two seconds and look at where the club ended.",
        "Do five without a ball and ten with one."],
        purpose: "Keeps short strokes moving through the ball", metric: .strokeBalance, strokes: [.pitch, .chip])
    static let feetTogether = Drill(name: "Narrow stance", steps: [
        "Stand with your feet almost touching and a wedge in your hands.",
        "Chip ten balls a short way, slowly enough to stay in balance.",
        "If you have to step, make the next one softer.",
        "Go back to your normal stance and keep the same easy pace."],
        purpose: "Calms the start and end of a short stroke", metric: .tempoRatio, strokes: [.pitch, .chip])

    // MARK: Putting

    static let metronomePutts = Drill(name: "Putt to the beat", steps: [
        "Set the app's metronome to your putting tempo.",
        "Without a ball, start back on the first tone and pass the ball position on the last.",
        "Roll ten putts from about two steps, starting every one on the beat.",
        "Turn the sound off and roll ten more."],
        purpose: "Gives every putt the same timing", metric: .tempoRatio, strokes: [.putt])
    static let coinPendulum = Drill(name: "Two coins", steps: [
        "On a mat or carpet, put one coin a putter-head length behind the ball and one the same distance in front.",
        "Set both coins just outside the path of the putter.",
        "Stroke so the putter head reaches both coins, back and through.",
        "Roll ten, then move both coins out for a longer putt."],
        purpose: "Balances the stroke back and through", metric: .strokeBalance, strokes: [.putt])
    static let listenForIt = Drill(name: "Ears, not eyes", steps: [
        "Set up a step or two from the hole, or from a cup at home.",
        "After the strike, keep looking at the spot where the ball was.",
        "Wait until you hear the ball drop or stop before you look.",
        "Do three sets of five."],
        purpose: "Keeps the head still while the ball leaves", metric: .headPeakRotationAtImpact, strokes: [.putt])
    static let puttingLadder = Drill(name: "One step further", steps: [
        "Place tees or coins at three, four, five and six steps.",
        "Putt one ball to each in turn, trying to stop it beside the marker.",
        "Use a longer stroke for the longer putts, with the same count.",
        "Start again when a ball stops more than a step away."],
        purpose: "Links stroke length to distance", metric: .peakWristAngularVelocity, strokes: [.putt])
    static let teeGate = Drill(name: "Narrow gate", steps: [
        "Push two tees into the green a little wider than your putter head. At home, use two books.",
        "Swing the putter back and through the gate without a ball.",
        "Roll ten putts through it without touching either side.",
        "Make the gate slightly narrower and repeat."],
        purpose: "Repeats one path with the putter", metric: .planeDeviation, strokes: [.putt])
    static let forearmPutts = Drill(name: "Grip along the arm", steps: [
        "Hold the putter low so the top of the grip rests against the inside of your lead forearm.",
        "Make slow strokes, keeping the grip in light contact with the arm.",
        "Do ten without a ball.",
        "Hold the putter normally and roll ten short putts with the same quiet wrists."],
        purpose: "Quietens the wrists and forearms", metric: .wristRotationAtImpact, strokes: [.putt])
}
