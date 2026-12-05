#!/usr/bin/env python3
"""Generate a dependency-free Xcode project for the independent Vinlumis app."""
import hashlib
import os
import plistlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# The phone uses the exact web analysis and curve renderer; only its surrounding
# layout and stage navigation adapt to the smaller display.
trend_root = ROOT / "Resources" / "Trend"
trend_root.mkdir(parents=True, exist_ok=True)
for name in ("trend.js", "stats.css"):
    shared = ROOT.parent / "statistics-web" / name
    if shared.exists():
        (trend_root / name).write_bytes(shared.read_bytes())
    elif not (trend_root / name).is_file():
        raise FileNotFoundError(shared)
objects = {}
def uid(name):
    return hashlib.sha256(name.encode()).hexdigest()[:24].upper()
def obj(identifier, isa, **fields):
    key = uid(identifier)
    objects[key] = dict(isa=isa, **fields)
    return key
def configs(name, settings):
    ids = []
    for mode in ("Debug", "Release"):
        values = dict(settings)
        values.update(SWIFT_OPTIMIZATION_LEVEL="-Onone" if mode == "Debug" else "-O",
                      DEBUG_INFORMATION_FORMAT="dwarf" if mode == "Debug" else "dwarf-with-dsym",
                      VINLUMIS_APNS_ENVIRONMENT="sandbox" if mode == "Debug" else "production")
        ids.append(obj(name+mode, "XCBuildConfiguration", name=mode, buildSettings=values))
    return obj(name+"Configs", "XCConfigurationList", buildConfigurations=ids,
               defaultConfigurationIsVisible=0, defaultConfigurationName="Release")

common = dict(SWIFT_VERSION="5.0", IPHONEOS_DEPLOYMENT_TARGET="17.0", SDKROOT="iphoneos",
              TARGETED_DEVICE_FAMILY="1", CLANG_ENABLE_MODULES="YES", CODE_SIGN_STYLE="Automatic",
              MARKETING_VERSION="0.3.0", CURRENT_PROJECT_VERSION="103", GENERATE_INFOPLIST_FILE="NO",
              SWIFT_EMIT_LOC_STRINGS="YES")
refs = {}
for path in sorted((ROOT/"Sources").rglob("*.swift")):
    relative = str(path.relative_to(ROOT))
    refs[relative] = obj(relative, "PBXFileReference", lastKnownFileType="sourcecode.swift", path=relative, sourceTree="<group>")
app_product = obj("appProduct", "PBXFileReference", explicitFileType="wrapper.application", path="Vinlumis.app", sourceTree="BUILT_PRODUCTS_DIR")
widget_product = obj("widgetProduct", "PBXFileReference", explicitFileType="wrapper.app-extension", path="VinlumisLiveActivity.appex", sourceTree="BUILT_PRODUCTS_DIR")
watch_product = obj("watchProduct", "PBXFileReference", explicitFileType="wrapper.application", path="VinlumisWatch.app", sourceTree="BUILT_PRODUCTS_DIR")
products = obj("products", "PBXGroup", children=[app_product, widget_product, watch_product], name="Products", sourceTree="<group>")
assets = obj("assets", "PBXFileReference", lastKnownFileType="folder.assetcatalog", path="Resources/Assets.xcassets", sourceTree="<group>")
watch_assets = obj("watchAssets", "PBXFileReference", lastKnownFileType="folder.assetcatalog", path="Resources/WatchAssets.xcassets", sourceTree="<group>")
privacy = obj("privacy", "PBXFileReference", lastKnownFileType="text.xml", path="Resources/PrivacyInfo.xcprivacy", sourceTree="<group>")
trend_assets = obj("trendAssets", "PBXFileReference", lastKnownFileType="folder", path="Resources/Trend", sourceTree="<group>")
root_group = obj("rootGroup", "PBXGroup", children=list(refs.values())+[assets, watch_assets, privacy, trend_assets, products], sourceTree="<group>")
targets = []
for name, product, bundle, folders, info in (
    ("Vinlumis",app_product,"com.vinlumis.ios",("App","Core","Shared","Reminder"),"App-Info.plist"),
    ("VinlumisLiveActivity",widget_product,"com.vinlumis.ios.liveactivity",("Widget","Shared"),"Widget-Info.plist"),
    ("VinlumisWatch",watch_product,"com.vinlumis.ios.watchkitapp",("Watch","Reminder"),"Watch-Info.plist")):
    files = [obj(name+p,"PBXBuildFile",fileRef=r) for p,r in refs.items() if p.split("/")[1] in folders]
    sources = obj(name+"Sources", "PBXSourcesBuildPhase", buildActionMask=2147483647, files=files, runOnlyForDeploymentPostprocessing=0)
    frameworks = obj(name+"Frameworks", "PBXFrameworksBuildPhase", buildActionMask=2147483647, files=[], runOnlyForDeploymentPostprocessing=0)
    resources = obj(name+"Resources", "PBXResourcesBuildPhase", buildActionMask=2147483647,
                    files=[obj(name+"Assets", "PBXBuildFile", fileRef=watch_assets if name == "VinlumisWatch" else assets)]+[obj(name+"Privacy", "PBXBuildFile", fileRef=privacy)]+([obj(name+"Trend", "PBXBuildFile", fileRef=trend_assets)] if name == "Vinlumis" else []), runOnlyForDeploymentPostprocessing=0)
    settings = dict(common, PRODUCT_BUNDLE_IDENTIFIER=bundle, PRODUCT_NAME=name, INFOPLIST_FILE=info,
                    LD_RUNPATH_SEARCH_PATHS=["$(inherited)","@executable_path/Frameworks","@executable_path/../../Frameworks"])
    if name == "VinlumisLiveActivity": settings.update(APPLICATION_EXTENSION_API_ONLY="YES", SKIP_INSTALL="YES", CODE_SIGN_ENTITLEMENTS="Widget.entitlements")
    elif name == "VinlumisWatch":
        settings.pop("IPHONEOS_DEPLOYMENT_TARGET", None)
        settings.update(SDKROOT="watchos", SUPPORTED_PLATFORMS="watchos watchsimulator", WATCHOS_DEPLOYMENT_TARGET="10.0", TARGETED_DEVICE_FAMILY="4", SKIP_INSTALL="YES", CODE_SIGN_ENTITLEMENTS="Watch.entitlements", ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon")
    else: settings.update(ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon", CODE_SIGN_ENTITLEMENTS="Vinlumis.entitlements")
    # A downloaded push profile applies only to the app; the widget uses its own profile.
    if name == "Vinlumis" and os.environ.get("VINLUMIS_APP_PROFILE"):
        settings.update(CODE_SIGN_STYLE="Manual", CODE_SIGN_IDENTITY="Apple Development",
                        PROVISIONING_PROFILE_SPECIFIER=os.environ["VINLUMIS_APP_PROFILE"])
    phases = [sources,frameworks,resources]
    dependencies = []
    if name == "Vinlumis":
        embed = obj("embedWidget", "PBXBuildFile", fileRef=widget_product, settings={"ATTRIBUTES":["RemoveHeadersOnCopy"]})
        phases.append(obj("embedPhase", "PBXCopyFilesBuildPhase", buildActionMask=2147483647, dstPath="", dstSubfolderSpec=13, files=[embed], name="Embed App Extensions", runOnlyForDeploymentPostprocessing=0))
        proxy = obj("widgetProxy", "PBXContainerItemProxy", containerPortal=uid("project"), proxyType=1, remoteGlobalIDString=uid("VinlumisLiveActivityTarget"), remoteInfo="VinlumisLiveActivity")
        dependencies.append(obj("widgetDependency", "PBXTargetDependency", target=uid("VinlumisLiveActivityTarget"), targetProxy=proxy))
        watch_embed = obj("embedWatch", "PBXBuildFile", fileRef=watch_product, settings={"ATTRIBUTES":["RemoveHeadersOnCopy"]})
        phases.append(obj("embedWatchPhase", "PBXCopyFilesBuildPhase", buildActionMask=2147483647, dstPath="$(CONTENTS_FOLDER_PATH)/Watch", dstSubfolderSpec=16, files=[watch_embed], name="Embed Watch App", runOnlyForDeploymentPostprocessing=0))
        watch_proxy = obj("watchProxy", "PBXContainerItemProxy", containerPortal=uid("project"), proxyType=1, remoteGlobalIDString=uid("VinlumisWatchTarget"), remoteInfo="VinlumisWatch")
        dependencies.append(obj("watchDependency", "PBXTargetDependency", target=uid("VinlumisWatchTarget"), targetProxy=watch_proxy))
    targets.append(obj(name+"Target","PBXNativeTarget",buildConfigurationList=configs(name,settings),
        buildPhases=phases,buildRules=[],dependencies=dependencies,name=name,productName=name,productReference=product,
        productType="com.apple.product-type.app-extension" if name == "VinlumisLiveActivity" else "com.apple.product-type.application"))
project = obj("project","PBXProject",attributes={"LastUpgradeCheck":"2660"},buildConfigurationList=configs("project",{}),
    compatibilityVersion="Xcode 14.0",developmentRegion="zh-Hans",hasScannedForEncodings=0,knownRegions=["en","zh-Hans","Base"],
    mainGroup=root_group,productRefGroup=products,projectDirPath="",projectRoot="",targets=targets)
directory = ROOT/"Vinlumis.xcodeproj"
directory.mkdir(exist_ok=True)
(directory/"project.pbxproj").write_bytes(plistlib.dumps(dict(archiveVersion="1",classes={},objectVersion="56",objects=objects,rootObject=project)))
base = dict(CFBundleDevelopmentRegion="zh_CN", CFBundleExecutable="$(EXECUTABLE_NAME)",CFBundleIdentifier="$(PRODUCT_BUNDLE_IDENTIFIER)",
    CFBundleInfoDictionaryVersion="6.0",CFBundleName="$(PRODUCT_NAME)",CFBundleShortVersionString="$(MARKETING_VERSION)",CFBundleVersion="$(CURRENT_PROJECT_VERSION)")
(ROOT/"Vinlumis.entitlements").write_bytes(plistlib.dumps({"aps-environment": "development", "com.apple.security.application-groups": ["group.com.vinlumis.ios.temperature"]}))
(ROOT/"Widget.entitlements").write_bytes(plistlib.dumps({"com.apple.security.application-groups": ["group.com.vinlumis.ios.temperature"]}))
(ROOT/"Watch.entitlements").write_bytes(plistlib.dumps({"aps-environment": "development"}))
(ROOT/"Watch-Info.plist").write_bytes(plistlib.dumps(dict(base, CFBundleDisplayName="Vinlumis", CFBundlePackageType="APPL", WKApplication=True, WKCompanionAppBundleIdentifier="com.vinlumis.ios", WKRunsIndependentlyOfCompanionApp=False, VinlumisAPNsEnvironment="$(VINLUMIS_APNS_ENVIRONMENT)")))
(ROOT/"App-Info.plist").write_bytes(plistlib.dumps(dict(base,CFBundleDisplayName="Vinlumis",CFBundlePackageType="APPL",
    ITSAppUsesNonExemptEncryption=False, VinlumisAPNsEnvironment="$(VINLUMIS_APNS_ENVIRONMENT)",
    NSBluetoothAlwaysUsageDescription="连接驭酒仪，接收温度变化并在锁屏和灵动岛显示酒温。",UIBackgroundModes=["bluetooth-central"],
    NSCameraUsageDescription="拍摄葡萄酒酒标，用于识别并填写本次醒酒的酒款信息。",
    NSSupportsLiveActivities=True,UILaunchScreen={},UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait"])))
(ROOT/"Widget-Info.plist").write_bytes(plistlib.dumps(dict(base,CFBundleDisplayName="驭酒仪实时活动",CFBundlePackageType="XPC!",
    NSExtension={"NSExtensionPointIdentifier":"com.apple.widgetkit-extension"})))
schemes = directory/"xcshareddata/xcschemes"
schemes.mkdir(parents=True,exist_ok=True)
reference = f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{targets[0]}" BuildableName="Vinlumis.app" BlueprintName="Vinlumis" ReferencedContainer="container:Vinlumis.xcodeproj"/>'
(schemes/"Vinlumis.xcscheme").write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2660" version="1.3"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{reference}</BuildActionEntry></BuildActionEntries></BuildAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></LaunchAction><ProfileAction buildConfiguration="Release"/><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>
''')
print(directory)
