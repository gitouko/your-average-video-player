"""Generates App/YourAverageVideoPlayer.xcodeproj/project.pbxproj (Xcode 16+ format with
file-system-synchronized folders, so new Swift files need no project edits)."""
import sys

ID = {
    "project": "7A0000000000000000000001",
    "app": "7A0000000000000000000002",
    "tests": "7A0000000000000000000003",
    "appRef": "7A0000000000000000000010",
    "testsRef": "7A0000000000000000000011",
    "plistRef": "7A0000000000000000000012",
    "srcGroup": "7A0000000000000000000020",
    "testGroup": "7A0000000000000000000021",
    "mainGroup": "7A0000000000000000000022",
    "productsGroup": "7A0000000000000000000023",
    "coreScript": "7A0000000000000000000030",
    "appSources": "7A0000000000000000000031",
    "appFrameworks": "7A0000000000000000000032",
    "appResources": "7A0000000000000000000033",
    "testSources": "7A0000000000000000000034",
    "testFrameworks": "7A0000000000000000000035",
    "testResources": "7A0000000000000000000036",
    "proxy": "7A0000000000000000000040",
    "dependency": "7A0000000000000000000041",
    "projList": "7A0000000000000000000050",
    "appList": "7A0000000000000000000051",
    "testList": "7A0000000000000000000052",
    "projDebug": "7A0000000000000000000060",
    "projRelease": "7A0000000000000000000061",
    "appDebug": "7A0000000000000000000062",
    "appRelease": "7A0000000000000000000063",
    "testDebug": "7A0000000000000000000064",
    "testRelease": "7A0000000000000000000065",
}

def settings(d, indent=4):
    pad = "\t" * indent
    out = []
    for k in sorted(d):
        v = d[k]
        if isinstance(v, list):
            items = "".join(f"{pad}\t{q(x)},\n" for x in v)
            out.append(f"{pad}{k} = (\n{items}{pad});\n")
        else:
            out.append(f"{pad}{k} = {q(v)};\n")
    return "".join(out)

def q(v):
    v = str(v)
    safe = all(c.isalnum() or c in "._/" for c in v) and v != ""
    return v if safe else '"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"'

project_common = {
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "CLANG_CXX_LANGUAGE_STANDARD": "gnu++17",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "ENABLE_STRICT_OBJC_MSGSEND": "YES",
    "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "IPHONEOS_DEPLOYMENT_TARGET": "17.0",
    "SDKROOT": "iphoneos",
    "SWIFT_STRICT_CONCURRENCY": "minimal",
    "SWIFT_VERSION": "5.0",
}
project_debug = dict(project_common, **{
    "DEBUG_INFORMATION_FORMAT": "dwarf",
    "ENABLE_TESTABILITY": "YES",
    "GCC_OPTIMIZATION_LEVEL": "0",
    "ONLY_ACTIVE_ARCH": "YES",
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG $(inherited)",
    "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
})
project_release = dict(project_common, **{
    "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
    "SWIFT_COMPILATION_MODE": "wholemodule",
    "VALIDATE_PRODUCT": "YES",
})
app = {
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
    "CODE_SIGN_STYLE": "Automatic",
    "CURRENT_PROJECT_VERSION": "1",
    "DEAD_CODE_STRIPPING": "YES",
    "GENERATE_INFOPLIST_FILE": "YES",
    "INFOPLIST_FILE": "Info.plist",
    "INFOPLIST_KEY_CFBundleDisplayName": "Your average video player",
    "INFOPLIST_KEY_LSApplicationCategoryType": "public.app-category.entertainment",
    "INFOPLIST_KEY_UIApplicationSceneManifest_Generation": "YES",
    "INFOPLIST_KEY_UIApplicationSupportsIndirectInputEvents": "YES",
    "INFOPLIST_KEY_UILaunchScreen_Generation": "YES",
    "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad": "UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
    "INFOPLIST_KEY_UISupportedInterfaceOrientations_iPhone": "UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
    "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
    "LIBRARY_SEARCH_PATHS": ["$(inherited)", "$(TARGET_TEMP_DIR)/CoreBuild/lib"],
    "MARKETING_VERSION": "1.0.0",
    "OTHER_LDFLAGS": ["$(inherited)", "-lyavpcore", "-lpocketsphinx", "-lc++", "-framework", "Accelerate"],
    "PRODUCT_BUNDLE_IDENTIFIER": "com.gitouko.youraveragevideoplayer",
    "PRODUCT_NAME": "$(TARGET_NAME)",
    "SWIFT_EMIT_LOC_STRINGS": "YES",
    "SWIFT_INCLUDE_PATHS": ["$(inherited)", "$(SRCROOT)/../Core/include"],
    "TARGETED_DEVICE_FAMILY": "1,2",
}
tests = {
    "BUNDLE_LOADER": "$(TEST_HOST)",
    "CODE_SIGN_STYLE": "Automatic",
    "CURRENT_PROJECT_VERSION": "1",
    "GENERATE_INFOPLIST_FILE": "YES",
    "MARKETING_VERSION": "1.0.0",
    "PRODUCT_BUNDLE_IDENTIFIER": "com.gitouko.youraveragevideoplayer.tests",
    "PRODUCT_NAME": "$(TARGET_NAME)",
    "SWIFT_INCLUDE_PATHS": ["$(inherited)", "$(SRCROOT)/../Core/include"],
    "TARGETED_DEVICE_FAMILY": "1,2",
    "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/YourAverageVideoPlayer.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/YourAverageVideoPlayer",
}

def config(id_, name, s):
    return f"""\t\t{id_} /* {name} */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{settings(s)}\t\t\t}};
\t\t\tname = {name};
\t\t}};
"""

def phase(id_, isa, name):
    return f"""\t\t{id_} /* {name} */ = {{
\t\t\tisa = {isa};
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
"""

I = ID
out = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 77;
\tobjects = {{

/* Begin PBXContainerItemProxy section */
\t\t{I['proxy']} /* PBXContainerItemProxy */ = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {I['project']} /* Project object */;
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {I['app']};
\t\t\tremoteInfo = YourAverageVideoPlayer;
\t\t}};
/* End PBXContainerItemProxy section */

/* Begin PBXFileReference section */
\t\t{I['appRef']} /* YourAverageVideoPlayer.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = YourAverageVideoPlayer.app; sourceTree = BUILT_PRODUCTS_DIR; }};
\t\t{I['testsRef']} /* YourAverageVideoPlayerTests.xctest */ = {{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = YourAverageVideoPlayerTests.xctest; sourceTree = BUILT_PRODUCTS_DIR; }};
\t\t{I['plistRef']} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = "<group>"; }};
/* End PBXFileReference section */

/* Begin PBXFileSystemSynchronizedRootGroup section */
\t\t{I['srcGroup']} /* Sources */ = {{
\t\t\tisa = PBXFileSystemSynchronizedRootGroup;
\t\t\tpath = Sources;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{I['testGroup']} /* Tests */ = {{
\t\t\tisa = PBXFileSystemSynchronizedRootGroup;
\t\t\tpath = Tests;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXFileSystemSynchronizedRootGroup section */

/* Begin PBXFrameworksBuildPhase section */
{phase(I['appFrameworks'], 'PBXFrameworksBuildPhase', 'Frameworks')}{phase(I['testFrameworks'], 'PBXFrameworksBuildPhase', 'Frameworks')}/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{I['mainGroup']} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{I['srcGroup']} /* Sources */,
\t\t\t\t{I['testGroup']} /* Tests */,
\t\t\t\t{I['plistRef']} /* Info.plist */,
\t\t\t\t{I['productsGroup']} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{I['productsGroup']} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{I['appRef']} /* YourAverageVideoPlayer.app */,
\t\t\t\t{I['testsRef']} /* YourAverageVideoPlayerTests.xctest */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{I['app']} /* YourAverageVideoPlayer */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {I['appList']} /* Build configuration list for PBXNativeTarget "YourAverageVideoPlayer" */;
\t\t\tbuildPhases = (
\t\t\t\t{I['coreScript']} /* Build core */,
\t\t\t\t{I['appSources']} /* Sources */,
\t\t\t\t{I['appFrameworks']} /* Frameworks */,
\t\t\t\t{I['appResources']} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tfileSystemSynchronizedGroups = (
\t\t\t\t{I['srcGroup']} /* Sources */,
\t\t\t);
\t\t\tname = YourAverageVideoPlayer;
\t\t\tpackageProductDependencies = (
\t\t\t);
\t\t\tproductName = YourAverageVideoPlayer;
\t\t\tproductReference = {I['appRef']} /* YourAverageVideoPlayer.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
\t\t{I['tests']} /* YourAverageVideoPlayerTests */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {I['testList']} /* Build configuration list for PBXNativeTarget "YourAverageVideoPlayerTests" */;
\t\t\tbuildPhases = (
\t\t\t\t{I['testSources']} /* Sources */,
\t\t\t\t{I['testFrameworks']} /* Frameworks */,
\t\t\t\t{I['testResources']} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t\t{I['dependency']} /* PBXTargetDependency */,
\t\t\t);
\t\t\tfileSystemSynchronizedGroups = (
\t\t\t\t{I['testGroup']} /* Tests */,
\t\t\t);
\t\t\tname = YourAverageVideoPlayerTests;
\t\t\tpackageProductDependencies = (
\t\t\t);
\t\t\tproductName = YourAverageVideoPlayerTests;
\t\t\tproductReference = {I['testsRef']} /* YourAverageVideoPlayerTests.xctest */;
\t\t\tproductType = "com.apple.product-type.bundle.unit-test";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{I['project']} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 1600;
\t\t\t\tLastUpgradeCheck = 1600;
\t\t\t\tTargetAttributes = {{
\t\t\t\t\t{I['app']} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 16.0;
\t\t\t\t\t}};
\t\t\t\t\t{I['tests']} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 16.0;
\t\t\t\t\t\tTestTargetID = {I['app']};
\t\t\t\t\t}};
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {I['projList']} /* Build configuration list for PBXProject "YourAverageVideoPlayer" */;
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t);
\t\t\tmainGroup = {I['mainGroup']};
\t\t\tminimizedProjectReferenceProxies = 1;
\t\t\tpreferredProjectObjectVersion = 77;
\t\t\tproductRefGroup = {I['productsGroup']} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{I['app']} /* YourAverageVideoPlayer */,
\t\t\t\t{I['tests']} /* YourAverageVideoPlayerTests */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
{phase(I['appResources'], 'PBXResourcesBuildPhase', 'Resources')}{phase(I['testResources'], 'PBXResourcesBuildPhase', 'Resources')}/* End PBXResourcesBuildPhase section */

/* Begin PBXShellScriptBuildPhase section */
\t\t{I['coreScript']} /* Build core */ = {{
\t\t\tisa = PBXShellScriptBuildPhase;
\t\t\talwaysOutOfDate = 1;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\tinputFileListPaths = (
\t\t\t);
\t\t\tinputPaths = (
\t\t\t);
\t\t\tname = "Build core";
\t\t\toutputFileListPaths = (
\t\t\t);
\t\t\toutputPaths = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t\tshellPath = /bin/sh;
\t\t\tshellScript = "\\"${{SRCROOT}}/../Scripts/build-core.sh\\"\\n";
\t\t}};
/* End PBXShellScriptBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
{phase(I['appSources'], 'PBXSourcesBuildPhase', 'Sources')}{phase(I['testSources'], 'PBXSourcesBuildPhase', 'Sources')}/* End PBXSourcesBuildPhase section */

/* Begin PBXTargetDependency section */
\t\t{I['dependency']} /* PBXTargetDependency */ = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {I['app']} /* YourAverageVideoPlayer */;
\t\t\ttargetProxy = {I['proxy']} /* PBXContainerItemProxy */;
\t\t}};
/* End PBXTargetDependency section */

/* Begin XCBuildConfiguration section */
{config(I['projDebug'], 'Debug', project_debug)}{config(I['projRelease'], 'Release', project_release)}{config(I['appDebug'], 'Debug', app)}{config(I['appRelease'], 'Release', app)}{config(I['testDebug'], 'Debug', tests)}{config(I['testRelease'], 'Release', tests)}/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
"""
for lid, name, d, r in [("projList", 'PBXProject "YourAverageVideoPlayer"', "projDebug", "projRelease"),
                        ("appList", 'PBXNativeTarget "YourAverageVideoPlayer"', "appDebug", "appRelease"),
                        ("testList", 'PBXNativeTarget "YourAverageVideoPlayerTests"', "testDebug", "testRelease")]:
    out += f"""\t\t{I[lid]} /* Build configuration list for {name} */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{I[d]} /* Debug */,
\t\t\t\t{I[r]} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
"""
out += f"""/* End XCConfigurationList section */
\t}};
\trootObject = {I['project']} /* Project object */;
}}
"""
open(sys.argv[1], "w").write(out)
