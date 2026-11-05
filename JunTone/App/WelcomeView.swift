import SwiftUI

struct WelcomeView: View {
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "music.note")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            Text("钧天")
                .font(.largeTitle.weight(.medium))

            Text("Your Music. Your Way.")
                .font(.title3)
                .foregroundStyle(.secondary)

            Text("你的音乐，由你定义。")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minWidth: 640, minHeight: 420)
        .padding(32)
    }
}

#Preview {
    WelcomeView()
}
