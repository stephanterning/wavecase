import SwiftUI
import UIKit

struct NativeWaveform: View {
    let peaks: [Double]
    let duration: Double
    let position: Double
    let seek: (Double) -> Void
    let adjust: (Double) -> Void
    let comment: (ClosedRange<Double>) -> Void

    @State private var zoom = 1.0
    @State private var offset = 0.0
    @State private var selection: ClosedRange<Double>?

    var body: some View {
        VStack(spacing: 6) {
            Canvas { context, size in
                guard !peaks.isEmpty, duration > 0, size.width > 0 else { return }
                let visibleDuration = duration / zoom
                let start = offset * duration
                if let selection, selection.upperBound >= start, selection.lowerBound <= start + visibleDuration {
                    let left = max(0, (selection.lowerBound - start) / visibleDuration * size.width)
                    let right = min(size.width, (selection.upperBound - start) / visibleDuration * size.width)
                    context.fill(Path(CGRect(x: left, y: 0, width: max(2, right - left), height: size.height)),
                                 with: .color(.accentColor.opacity(0.18)))
                }

                let bars = max(1, Int(size.width / 3))
                for bar in 0..<bars {
                    let ratio = Double(bar) / Double(bars)
                    let time = offset + ratio / zoom
                    let index = min(peaks.count - 1, max(0, Int(time * Double(peaks.count))))
                    let height = max(2, min(abs(peaks[index]), 1) * size.height)
                    let rect = CGRect(x: ratio * size.width, y: (size.height - height) / 2, width: 2, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1),
                                 with: .color(time * duration <= position ? .accentColor : .secondary.opacity(0.4)))
                }

                let playhead = (position - start) / visibleDuration
                if (0...1).contains(playhead) {
                    let x = min(max(playhead * size.width, 0.75), size.width - 0.75)
                    var cursor = Path()
                    cursor.move(to: CGPoint(x: x, y: 0))
                    cursor.addLine(to: CGPoint(x: x, y: size.height))
                    context.stroke(cursor, with: .color(.accentColor), lineWidth: 1.5)
                }
            }
            .overlay {
                WaveformInteraction(zoom: zoom) { x in
                    seek(seconds(x))
                } pan: { delta in
                    offset = min(max(offset - delta / zoom, 0), 1 - 1 / zoom)
                } pinch: { scale, x in
                    let anchor = offset + x / zoom
                    zoom = min(max(zoom * scale, 1), 8)
                    offset = min(max(anchor - x / zoom, 0), 1 - 1 / zoom)
                } select: { start, end, complete in
                    let first = seconds(start)
                    let last = seconds(end)
                    let range = min(first, last)...max(first, last)
                    if complete {
                        selection = nil
                        comment(range)
                    } else {
                        selection = range
                    }
                } cancel: {
                    selection = nil
                }
                .accessibilityHidden(true)
            }
            .frame(height: 82)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Waveform")
            .accessibilityValue(Text("\(wavecasePlaybackTime(position)) of \(wavecasePlaybackTime(duration))"))
            .accessibilityAdjustableAction {
                switch $0 {
                case .increment: adjust(min(position + 5, duration))
                case .decrement: adjust(max(position - 5, 0))
                @unknown default: break
                }
            }
            .accessibilityAction(named: Text("Add feedback at current position")) {
                let current = min(max(position, 0), duration)
                comment(current...current)
            }
            timeRuler
            if zoom > 1 {
                Slider(value: $offset, in: 0...max(0.0001, 1 - 1 / zoom))
                    .accessibilityLabel("Waveform scroll position")
                    .accessibilityValue(Text("\(wavecasePlaybackTime(seconds(0))) to \(wavecasePlaybackTime(seconds(1)))"))
            }
        }
    }

    private var timeRuler: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(wavecasePlaybackTime(seconds(0)))
                Spacer(minLength: 8)
                Text(wavecasePlaybackTime(seconds(1.0 / 3)))
                Spacer(minLength: 8)
                Text(wavecasePlaybackTime(seconds(2.0 / 3)))
                Spacer(minLength: 8)
                Text(wavecasePlaybackTime(seconds(1)))
            }
            .lineLimit(1)
            HStack {
                Text(wavecasePlaybackTime(seconds(0)))
                Spacer(minLength: 8)
                Text(wavecasePlaybackTime(seconds(1)))
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private func seconds(_ ratio: Double) -> Double {
        min(max(offset + ratio / zoom, 0), 1) * duration
    }
}

private struct WaveformInteraction: UIViewRepresentable {
    let zoom: Double
    let tap: (Double) -> Void
    let pan: (Double) -> Void
    let pinch: (Double, Double) -> Void
    let select: (Double, Double, Bool) -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let coordinator = context.coordinator
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
        let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.held))
        let magnify = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinched))
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        hold.delegate = coordinator
        magnify.delegate = coordinator
        hold.minimumPressDuration = 0.45
        tap.require(toFail: hold)
        for gesture in [tap, pan, hold, magnify] { view.addGestureRecognizer(gesture) }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.owner = self
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var owner: WaveformInteraction
        private var selectionStart: Double?

        init(owner: WaveformInteraction) { self.owner = owner }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: pan.view)
                return owner.zoom > 1 && abs(velocity.x) > abs(velocity.y)
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UILongPressGestureRecognizer) ||
                (otherGestureRecognizer is UIPinchGestureRecognizer && gestureRecognizer is UILongPressGestureRecognizer)
        }

        private func location(_ gesture: UIGestureRecognizer) -> Double {
            gesture.location(in: gesture.view).x / max(1, gesture.view?.bounds.width ?? 1)
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            if gesture.state == .ended { owner.tap(location(gesture)) }
        }

        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            if gesture.state == .changed {
                owner.pan(gesture.translation(in: gesture.view).x / max(1, gesture.view?.bounds.width ?? 1))
                gesture.setTranslation(.zero, in: gesture.view)
            }
        }

        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began {
                selectionStart = nil
                owner.cancel()
            }
            if gesture.state == .changed {
                owner.pinch(gesture.scale, location(gesture))
                gesture.scale = 1
            }
        }

        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            let current = location(gesture)
            switch gesture.state {
            case .began:
                selectionStart = current
                owner.select(current, current, false)
            case .changed:
                if gesture.numberOfTouches > 1 {
                    selectionStart = nil
                    owner.cancel()
                } else if let selectionStart {
                    owner.select(selectionStart, current, false)
                }
            case .ended:
                if let selectionStart, let view = gesture.view, view.bounds.contains(gesture.location(in: view)) {
                    owner.select(selectionStart, current, true)
                } else {
                    owner.cancel()
                }
                selectionStart = nil
            case .cancelled, .failed:
                selectionStart = nil
                owner.cancel()
            default:
                break
            }
        }
    }
}
