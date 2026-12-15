import BackgroundAssets
import ExtensionFoundation
import StoreKit

/// Apple-hosted Background Assets downloader extension for Hortensia
/// (com.laa-inc.laa). The system schedules essential/prefetch packs itself;
/// `StoreDownloaderExtension` answers which on-demand packs the app may
/// request. Do not implement inherited BADownloaderExtension requirements
/// (see StoreKit's SKDownloaderExtension.h); ExtensionKit activates this
/// extension at the background-asset-downloader-extension point.
@available(iOS 26.0, macOS 26.0, *)
@main
struct HortensiaBackgroundAssetsExtension: StoreDownloaderExtension {
    func shouldDownload(_ assetPack: AssetPack) -> Bool {
        LAAHostedAssetPackID(rawValue: assetPack.id) != nil
    }
}
