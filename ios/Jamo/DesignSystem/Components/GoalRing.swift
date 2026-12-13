import SwiftUI

/// design-system.md §11.6: 8 pt stroke, track tertiarySystemFill, progress gold, percentage in
/// the centre. A reached goal shows the gold seal (gold means "yours, achieved").
struct GoalRing: View {
    /// 0…100.
    let percent: Int
    var size: CGFloat = 56

    var body: some View {
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: 8)
            Circle()
                .trim(from: 0, to: CGFloat(percent) / 100)
                .stroke(Color(.gold), style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if percent >= 100 {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(Color(.gold))
                    .font(.title3)
            } else {
                Text("\(percent)%")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(percent >= 100 ? Text("Reached") : Text("\(percent) percent"))
    }
}

#Preview {
    HStack { GoalRing(percent: 0); GoalRing(percent: 40); GoalRing(percent: 100) }.padding()
}
