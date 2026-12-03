import AppKit
import SwiftUI
import GuardianInventory


struct GuardianUpdateReminderView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var controller: GuardianReminderController
    let reminder: GuardianOperatingSystemReminder

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Auto Guardian Notice", systemImage: "shield.checkered")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.74))

                Text("A system update is managed")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                Text("macOS \(reminder.requiredVersion.replacingOccurrences(of: "macOS ", with: "")) must be installed by the organization deadline.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Image(systemName: "clock.badge.checkmark")
                    Text(reminder.remainingTime())
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                Spacer(minLength: 8)

                HStack(spacing: 10) {
                    Button {
                        controller.deferReminder()
                        controller.dismissPreview()
                        dismiss()
                    } label: {
                        Label("Snooze for 1 hour", systemImage: "moon.zzz")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .guardianPointingCursor()

                    Button {
                        controller.openSoftwareUpdate()
                        controller.deferReminder()
                        controller.dismissPreview()
                        dismiss()
                    } label: {
                        Label("Open Software Update", systemImage: "arrow.up.forward.app")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.49, green: 0.76, blue: 0.58))
                    .guardianPointingCursor()
                }
            }
            .padding(24)
            .frame(width: 390, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.055, green: 0.18, blue: 0.23),
                        Color(red: 0.09, green: 0.29, blue: 0.27)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )

            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Deadline timeline")
                        .font(.system(size: 13, weight: .bold))
                    Spacer()
                    Image(systemName: "calendar.badge.exclamationmark")
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Required deadline")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                    Text(reminder.deadline.formatted(date: .long, time: .shortened))
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 8) {
                    statusRow("Detection", "Checked through macOS DDM state")
                    statusRow("Enforcement", "Managed by macOS and MDM")
                    if let build = reminder.requiredBuild {
                        statusRow("Target build", build)
                    }
                }

                Spacer()
                Text("This companion cannot postpone or prove the MDM installation deadline.")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            .padding(22)
            .frame(width: 250)
            .background(Color(red: 0.97, green: 0.98, blue: 0.96))
        }
        .frame(height: 310)
        .overlay(alignment: .topTrailing) {
            Button {
                if reminder.identifier == "app-guardian-preview" {
                    controller.dismissPreview()
                } else {
                    controller.deferReminder()
                }
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .guardianPointingCursor()
            .padding(12)
            .help("Close App Guardian reminder")
            .accessibilityLabel("Close App Guardian reminder")
            .keyboardShortcut(.cancelAction)
        }
    }

    private func statusRow(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(Color(red: 0.18, green: 0.55, blue: 0.42)).frame(width: 7, height: 7).padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 9, weight: .bold))
                Text(detail).font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
    }
}
