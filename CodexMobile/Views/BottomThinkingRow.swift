import SwiftUI

struct BottomThinkingRow: View {
    var body: some View {
        ZStack(alignment: .leading) {
            Text("Thinking…")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.white)
                .shimmering()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("Bottom Thinking Row") {
    ZStack {
        CodexBackgroundGradient()

        VStack(alignment: .leading) {
            BottomThinkingRow()
            Spacer()
        }
        .padding(24)
    }
}
