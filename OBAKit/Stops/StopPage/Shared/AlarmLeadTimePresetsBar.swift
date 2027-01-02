//
//  AlarmLeadTimePresetsBar.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Compact horizontal quick-chip bar on the Stop page for switching the rider's
/// default departure alarm lead time (`1m`, `5m`, `10m`, `15m`) and surfacing
/// when Quiet Hours DND is currently active.
struct AlarmLeadTimePresetsBar: View {
    let isQuietHoursActive: Bool
    let onSelectPreset: (Int) -> Void

    @AppStorage(UserDefaultsStore.defaultAlarmLeadTimeMinutesKey)
    private var selectedLeadTime: Int = AlarmLeadTime.defaultMinutes

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Label(
                    OBALoc(
                        "stop_page.alarm_presets.label",
                        value: "Alarm",
                        comment: "Short label beside the default alarm lead-time quick chips on the Stop page."
                    ),
                    systemImage: "bell"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

                ForEach(AlarmLeadTime.presets, id: \.self) { minutes in
                    presetChip(minutes)
                }

                if isQuietHoursActive {
                    Label(
                        OBALoc(
                            "stop_page.alarm_presets.quiet_hours_active",
                            value: "Quiet Hours on",
                            comment: "Badge shown beside the alarm lead-time quick chips on the Stop page when Quiet Hours DND is currently active."
                        ),
                        systemImage: "moon.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
            }
            .padding(.horizontal, 16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            OBALoc(
                "stop_page.alarm_presets.a11y_label",
                value: "Default alarm lead time",
                comment: "VoiceOver container label for the default alarm lead-time quick chips on the Stop page."
            )
        )
    }

    private func presetChip(_ minutes: Int) -> some View {
        let isSelected = AlarmLeadTime.clampedDefault(selectedLeadTime) == minutes
        return Button {
            selectedLeadTime = minutes
            onSelectPreset(minutes)
        } label: {
            Text(Formatters.shortMinutesText(minutes))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(
                    isSelected
                        ? Color(uiColor: ThemeColors.shared.brandTint)
                        : Color(uiColor: .secondarySystemFill),
                    in: Capsule()
                )
                // 44pt minimum touch target (HIG) while keeping the visual capsule compact.
                .frame(minHeight: GlassCircleMetrics.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("alarm_lead_time_chip_\(minutes)")
        .accessibilityLabel(AlarmTimePickerModel.label(forMinutes: minutes))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }
}

#Preview {
    VStack(spacing: 16) {
        AlarmLeadTimePresetsBar(isQuietHoursActive: false) { _ in }
        AlarmLeadTimePresetsBar(isQuietHoursActive: true) { _ in }
    }
    .padding(.vertical)
}
