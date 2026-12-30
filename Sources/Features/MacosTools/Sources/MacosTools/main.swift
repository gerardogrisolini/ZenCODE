import FeatureKit

@main
private enum MacosToolsMain {
    static func main() async {
        if DesktopInternalCommand.runIfRequested() { return }
        if DrawOverlayHelper.isRequested { DrawOverlayHelper.run() }
        await FeatureRunner.run([
            AnyFeatureTool(MacOSPermissionsTool()),
            AnyFeatureTool(MacOSCalendarTool()),
            AnyFeatureTool(MacOSRemindersTool()),
            AnyFeatureTool(MacOSContactsTool()),
            AnyFeatureTool(MacOSMailTool()),
            AnyFeatureTool(MacOSMessagesTool()),
            AnyFeatureTool(MacOSPhotosTool()),
            AnyFeatureTool(MacOSNotesTool()),
            AnyFeatureTool(DesktopRunTool()),
            AnyFeatureTool(DesktopScreenTool()),
            AnyFeatureTool(DesktopDrawTool())
        ])
    }
}
