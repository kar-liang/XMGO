import SwiftUI
import WidgetKit

/// Widget extension entry point (batch 10). The bundle contains only
/// the playback Live Activity — no home-screen widgets.
@main
struct XMGOActivityWidgetBundle: WidgetBundle {
    var body: some Widget {
        PlaybackLiveActivity()
    }
}
