import CoreAudio
import Foundation
import SuslikKit

// feature: meetings.call_record
/// Tells the call recorder whenever a process starts or stops using the microphone or playing sound: Core Audio's
/// listeners on its process list and on each process's IsRunningInput and IsRunningOutput, no polling. The processes
/// are read again on each change (CallAudioTap.processes, Suslik's own left out).
@MainActor
final class CallWatcher {
  private var changed: (() -> Void)?
  private var listening: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
  private var watched: Set<AudioObjectID> = []
  private let queue = DispatchQueue(label: "suslik.recorder.watch")

  func start(_ changed: @escaping () -> Void) {
    stop()
    self.changed = changed
    let system = AudioObjectID(kAudioObjectSystemObject)
    add(system, kAudioHardwarePropertyProcessObjectList)
    rewatch()
  }

  func stop() {
    for (obj, a, block) in listening { var addr = a; AudioObjectRemovePropertyListenerBlock(obj, &addr, queue, block) }
    listening = []
    watched = []
    changed = nil
  }

  private func add(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) {
    var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    let list = selector == kAudioHardwarePropertyProcessObjectList
    // Core Audio calls it on `queue`: a @Sendable block, so it is not taken for the main actor's and checked there.
    let block: AudioObjectPropertyListenerBlock = Self.block { [weak self] in self?.fire(list: list) }
    if AudioObjectAddPropertyListenerBlock(obj, &addr, queue, block) == noErr { listening.append((obj, addr, block)) }
  }

  /// A listener that hops to the main actor (made outside it, so it carries no main-actor isolation).
  private nonisolated static func block(_ fire: @escaping @MainActor () -> Void) -> AudioObjectPropertyListenerBlock {
    { @Sendable _, _ in DispatchQueue.main.async { MainActor.assumeIsolated { fire() } } }
  }

  private func fire(list: Bool) {
    if list { rewatch() }
    changed?()
  }

  /// Listens to each process in the list not listened to yet (a process that went takes its listeners with it).
  private func rewatch() {
    let processes = CallAudioTap.processes()
    let alive = Set(processes.map(\.id)).union([AudioObjectID(kAudioObjectSystemObject)])
    listening.removeAll { entry in
      guard !alive.contains(entry.0) else { return false }
      var addr = entry.1
      AudioObjectRemovePropertyListenerBlock(entry.0, &addr, queue, entry.2)
      return true
    }
    watched.formIntersection(alive)
    for p in processes where !watched.contains(p.id) {
      watched.insert(p.id)
      add(p.id, kAudioProcessPropertyIsRunningInput)
      add(p.id, kAudioProcessPropertyIsRunningOutput)
    }
  }
}
