import Foundation

/// One action of Claude's in a page, and the load it is meant for (FR-445b). An action waits
/// before and between its clicks, keys and scripts, and another call may load its own address in
/// the page meanwhile; references like e12 exist on most pages. So the browser asks right before
/// each of them whether the page is still the one the action was meant for.
final class PageTurn: @unchecked Sendable {
    @TaskLocal static var current: PageTurn?

    let load: Int
    private let lock = NSLock()
    private var begun = false

    init(load: Int) { self.load = load }

    /// Whether anything of the action reached the page.
    var acted: Bool { lock.withLock { begun } }
    func begins() { lock.withLock { begun = true } }
}
