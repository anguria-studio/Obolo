import AppKit
import OboloCore
import SwiftUI
import Testing

@MainActor
@Suite("Calendar day cells")
struct CalendarDayTests {
    @Test("Sliding a month keeps its days at full opacity")
    func slidingDayOpacity() throws {
        let fixture = TestFixture()
        defer { fixture.remove() }
        let model = fixture.makeModel()

        func fillOpacity(interactive: Bool) throws -> CGFloat {
            let cell = CalendarDayCell(
                model: model, day: fixture.now, menuIcons: CalendarMenuIcons(), occurrences: [],
                isInMonth: true, isInteractive: interactive, isToday: false, isSelected: false
            )
            let image = try #require(CalendarMenuIcons.bitmap(of: cell.frame(width: 80, height: 64)))
            let bitmap = NSBitmapImageRep(cgImage: image)
            // Sample the flat fill below the number and away from the rounded border.
            let fill = try #require(bitmap.colorAt(x: 40, y: 48))
            return fill.alphaComponent
        }

        let current = try fillOpacity(interactive: true)
        let neighbour = try fillOpacity(interactive: false)
        #expect(current > 0.95)
        #expect(abs(neighbour - current) < 0.01)
    }

    @Test("Both menus reuse the rendered icon until its appearance changes")
    func menuIconReuse() throws {
        let fixture = TestFixture()
        defer { fixture.remove() }
        var plan = fixture.subscription(name: "Books")
        let icons = CalendarMenuIcons()
        let first = try #require(icons.image(for: plan, colorScheme: .light))
        #expect(first.size == NSSize(width: 16, height: 16))
        #expect(first.representations.first?.pixelsWide == 32)
        #expect(icons.image(for: plan, colorScheme: .light) === first)
        plan.price = 25
        #expect(icons.image(for: plan, colorScheme: .light) === first)
        plan.name = "Music"
        let renamed = try #require(icons.image(for: plan, colorScheme: .light))
        #expect(renamed !== first)
        let dark = try #require(icons.image(for: plan, colorScheme: .dark))
        #expect(dark !== renamed)
        plan.icon = .symbol("star")
        let symbol = try #require(icons.image(for: plan, colorScheme: .dark))
        #expect(symbol !== dark)
        plan.status = .cancelled
        #expect(icons.image(for: plan, colorScheme: .dark) !== symbol)
    }
}
