import SwiftUI

struct AboutView: View {
    @EnvironmentObject var l10n: LocalizationManager

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
            
            Text(l10n.t("about.appName"))
                .font(.title)
                .bold()
            
            Text(String(format: l10n.t("about.versionFormat"), Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.17"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            
            Text(l10n.t("about.tagline"))
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            
            Divider()
            
            VStack(spacing: 8) {
                Text(l10n.t("about.howToUse"))
                    .font(.headline)
                
                VStack(alignment: .leading, spacing: 4) {
                    Label(l10n.t("about.step1"), systemImage: "1.circle")
                    Label(l10n.t("about.step2"), systemImage: "2.circle")
                    Label(l10n.t("about.step3"), systemImage: "3.circle")
                }
                .font(.caption)
            }
            
            Divider()
            
            VStack(spacing: 6) {
                HStack {
                    Link(l10n.t("about.github"), destination: URL(string: "https://github.com/luksiko/dopishi")!)
                        .font(.caption)
                    
                    Text("•")
                        .foregroundStyle(.secondary)
                    
                    Text(l10n.t("about.license"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(24)
        .frame(width: 350, height: 400)
    }
}
