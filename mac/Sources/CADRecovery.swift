import Foundation

// A retry requests an observation only, never a gesture. Require actual verified
// geometry changes to grant another audit retry in the same task.
struct CADRecovery {
    private(set) var rounds = 0
    private var lastProgress = -1
    private(set) var progress = 0
    private(set) var loadingChecks = 0
    mutating func changed() { progress += 1 }
    mutating func waitForEditor() -> Bool {
        guard loadingChecks < 2 else { return false }
        loadingChecks += 1
        return true
    }
    mutating func retry(score:Int, missing:String) -> Bool {
        guard (0...100).contains(score), rounds < 3, progress > lastProgress,
              score < 70 || !missing.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {return false}
        rounds += 1
        lastProgress = progress
        return true
    }
    static func test() -> Bool {
        var r = Self()
        guard r.waitForEditor(), r.waitForEditor(), !r.waitForEditor(),
              !r.retry(score:98,missing:" "), !r.retry(score:80,missing:""),
              !r.retry(score:-1,missing:""), r.retry(score:5,missing:"工作平面为空"),
              !r.retry(score:5,missing:"还是空的") else {return false}
        r.changed()
        guard r.retry(score:95,missing:"少了猫耳") else {return false}
        r.changed()
        guard r.retry(score:48,missing:"") else {return false}
        r.changed()
        return !r.retry(score:30,missing:"未完成")
    }
}
