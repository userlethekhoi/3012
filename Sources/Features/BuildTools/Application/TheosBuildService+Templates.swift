import Combine
import Darwin
import Foundation
import SwiftUI
import CryptoKit
import ZIPFoundation

extension TheosBuildService {
    // MARK: - 1-Tap Project Templates
    @discardableResult
    public func scaffoldTemplate(
        kind: TheosTemplateKind,
        tweakName rawName: String,
        packageID rawBundleID: String,
        bundleFilter rawFilter: String,
        in workspace: WorkspaceManager
    ) -> URL? {
        let cleanName = Self.sanitizeSymbolName(rawName, fallback: kind == .modMenuDylib ? "ModMenu3012" : "MyTweak3012")
        let rawPkg = rawBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let validPkgScalars = rawPkg.unicodeScalars.filter {
            ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57) || $0 == "." || $0 == "-"
        }
        let trimmedPkg = String(String.UnicodeScalarView(validPkgScalars)).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        let fallbackPkgSlug = cleanName.lowercased().replacingOccurrences(of: "_", with: "-")
        let cleanPkgID = trimmedPkg.isEmpty ? "com.dev.\(fallbackPkgSlug)" : trimmedPkg
        let cleanFilter = rawFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "com.apple.springboard"
            : rawFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let escapedFilter = Self.escapeXML(cleanFilter)

        let root = workspace.rootURL
        let files: [(relPath: String, content: String)]

        let plistContent = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>Filter</key>
        \t<dict>
        \t\t<key>Bundles</key>
        \t\t<array>
        \t\t\t<string>\(escapedFilter)</string>
        \t\t</array>
        \t</dict>
        </dict>
        </plist>
        """

        let controlContent = """
        Package: \(cleanPkgID)
        Name: \(cleanName)
        Version: 1.0.0
        Architecture: iphoneos-arm
        Description: Built with 3012 Mobile IDE
        Maintainer: 3012 Developer
        Author: 3012 Developer
        Section: Tweaks
        Depends: mobilesubstrate (>= 0.9.5000)
        """

        let workflowYML = Self.githubWorkflowTemplate(scheme: packageScheme)

        switch kind {
        case .standardTweak:
            let makefile = """
            TARGET := iphone:clang:latest:14.0
            INSTALL_TARGET_PROCESSES = SpringBoard
            ARCHS = arm64 arm64e

            include $(THEOS)/makefiles/common.mk

            TWEAK_NAME = \(cleanName)

            \(cleanName)_FILES = Tweak.x
            \(cleanName)_CFLAGS = -fobjc-arc

            include $(THEOS_MAKE_PATH)/tweak.mk
            """

            let tweakX = """
            #import <UIKit/UIKit.h>

            %hook SpringBoard

            - (void)applicationDidFinishLaunching:(id)application {
                %orig;
                NSLog(@"[\(cleanName)] Tweak loaded via 3012 Mobile IDE!");
            }

            %end
            """

            files = [
                ("Makefile", makefile),
                ("control", controlContent + "\n"),
                ("\(cleanName).plist", plistContent + "\n"),
                ("Tweak.x", tweakX + "\n"),
                (".github/workflows/theos-build.yml", workflowYML)
            ]

        case .modMenuDylib:
            let makefile = """
            export _LOGOS_DEFAULT_GENERATOR = internal
            TARGET := iphone:clang:latest:14.0
            ARCHS = arm64 arm64e

            include $(THEOS)/makefiles/common.mk

            TWEAK_NAME = \(cleanName)

            \(cleanName)_FILES = Tweak.xm MenuOverlayView.mm
            \(cleanName)_FRAMEWORKS = UIKit QuartzCore CoreGraphics
            \(cleanName)_CFLAGS = -fobjc-arc -Wno-deprecated-declarations

            include $(THEOS_MAKE_PATH)/tweak.mk
            """

            let overlayHeader = """
            #import <UIKit/UIKit.h>

            NS_ASSUME_NONNULL_BEGIN

            @interface MenuOverlayView : UIView
            + (instancetype)sharedMenu;
            - (void)installOnKeyWindow;
            - (BOOL)isFeatureEnabledForKey:(NSString *)key;
            @end

            NS_ASSUME_NONNULL_END
            """

            let overlayImpl = """
            #import "MenuOverlayView.h"
            #import <QuartzCore/QuartzCore.h>

            @interface MenuOverlayView ()
            @property (nonatomic, strong) UIButton *floatingToggleButton;
            @property (nonatomic, strong) UIView *panelView;
            @property (nonatomic, assign) BOOL isMenuExpanded;
            @end

            @implementation MenuOverlayView

            + (instancetype)sharedMenu {
                static MenuOverlayView *instance = nil;
                static dispatch_once_t onceToken;
                dispatch_once(&onceToken, ^{
                    instance = [[MenuOverlayView alloc] initWithFrame:CGRectMake(20, 96, 252, 224)];
                });
                return instance;
            }

            - (instancetype)initWithFrame:(CGRect)frame {
                self = [super initWithFrame:frame];
                if (self) {
                    self.backgroundColor = [UIColor clearColor];
                    self.layer.zPosition = 99999.0;
                    [self buildHUD];
                }
                return self;
            }

            - (void)buildHUD {
                self.floatingToggleButton = [UIButton buttonWithType:UIButtonTypeSystem];
                self.floatingToggleButton.frame = CGRectMake(0, 0, 46, 46);
                self.floatingToggleButton.backgroundColor = [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.94];
                [self.floatingToggleButton setTitle:@"3012" forState:UIControlStateNormal];
                [self.floatingToggleButton setTitleColor:[UIColor colorWithRed:0.06 green:0.72 blue:0.51 alpha:1.0] forState:UIControlStateNormal];
                self.floatingToggleButton.titleLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
                self.floatingToggleButton.layer.cornerRadius = 12.0;
                self.floatingToggleButton.layer.borderWidth = 1.2;
                self.floatingToggleButton.layer.borderColor = [UIColor colorWithRed:0.06 green:0.72 blue:0.51 alpha:0.85].CGColor;
                [self.floatingToggleButton addTarget:self action:@selector(toggleMenuVisibility) forControlEvents:UIControlEventTouchUpInside];

                UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleDrag:)];
                [self addGestureRecognizer:pan];
                [self addSubview:self.floatingToggleButton];

                self.panelView = [[UIView alloc] initWithFrame:CGRectMake(0, 52, 248, 168)];
                self.panelView.backgroundColor = [UIColor colorWithRed:0.06 green:0.08 blue:0.11 alpha:0.95];
                self.panelView.layer.cornerRadius = 12.0;
                self.panelView.layer.borderWidth = 1.0;
                self.panelView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
                self.panelView.hidden = YES;

                UILabel *header = [[UILabel alloc] initWithFrame:CGRectMake(12, 10, 224, 20)];
                header.text = @"\(cleanName) — Mod Menu";
                header.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold];
                header.textColor = [UIColor whiteColor];
                [self.panelView addSubview:header];

                [self addToggleRowAtY:44 title:@"God Mode / Feature 1" prefKey:@"mod_feature_1"];
                [self addToggleRowAtY:86 title:@"Speed Multiplier x2" prefKey:@"mod_feature_2"];
                [self addToggleRowAtY:128 title:@"No Cooldown" prefKey:@"mod_feature_3"];

                [self addSubview:self.panelView];
                self.isMenuExpanded = NO;
            }

            - (void)addToggleRowAtY:(CGFloat)y title:(NSString *)title prefKey:(NSString *)prefKey {
                UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(12, y, 162, 30)];
                label.text = title;
                label.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
                label.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
                [self.panelView addSubview:label];

                UISwitch *toggle = [[UISwitch alloc] init];
                toggle.center = CGPointMake(214, y + 15);
                toggle.transform = CGAffineTransformMakeScale(0.78, 0.78);
                toggle.onTintColor = [UIColor colorWithRed:0.06 green:0.72 blue:0.51 alpha:1.0];
                toggle.on = [[NSUserDefaults standardUserDefaults] boolForKey:prefKey];
                toggle.accessibilityIdentifier = prefKey;
                [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
                [self.panelView addSubview:toggle];
            }

            - (void)switchChanged:(UISwitch *)sender {
                NSString *key = sender.accessibilityIdentifier;
                if (key.length > 0) {
                    [[NSUserDefaults standardUserDefaults] setBool:sender.isOn forKey:key];
                }
            }

            - (void)toggleMenuVisibility {
                self.isMenuExpanded = !self.isMenuExpanded;
                self.panelView.hidden = !self.isMenuExpanded;
            }

            - (void)handleDrag:(UIPanGestureRecognizer *)pan {
                if (!self.superview) return;
                CGPoint delta = [pan translationInView:self.superview];
                self.center = CGPointMake(self.center.x + delta.x, self.center.y + delta.y);
                [pan setTranslation:CGPointZero inView:self.superview];
            }

            - (BOOL)isFeatureEnabledForKey:(NSString *)key {
                return [[NSUserDefaults standardUserDefaults] boolForKey:key];
            }

            - (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
                if (self.panelView.hidden) {
                    CGPoint pt = [self convertPoint:point toView:self.floatingToggleButton];
                    if ([self.floatingToggleButton pointInside:pt withEvent:event]) {
                        return self.floatingToggleButton;
                    }
                    return nil;
                }
                return [super hitTest:point withEvent:event];
            }

            - (void)installOnKeyWindow {
                dispatch_async(dispatch_get_main_queue(), ^{
                    UIWindow *targetWindow = nil;
                    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
                        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
                        UIWindowScene *ws = (UIWindowScene *)scene;
                        for (UIWindow *win in ws.windows) {
                            if (win.isKeyWindow) {
                                targetWindow = win;
                                break;
                            }
                        }
                        if (targetWindow) break;
                    }
                    if (!targetWindow) {
                        targetWindow = [UIApplication sharedApplication].windows.firstObject;
                    }
                    if (targetWindow && self.superview != targetWindow) {
                        [targetWindow addSubview:self];
                    }
                });
            }

            @end
            """

            let tweakXM = """
            #import <UIKit/UIKit.h>
            #import "MenuOverlayView.h"

            %hook UIWindow

            - (void)makeKeyAndVisible {
                %orig;
                [[MenuOverlayView sharedMenu] installOnKeyWindow];
            }

            %end

            %ctor {
                [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                                  object:nil
                                                                   queue:[NSOperationQueue mainQueue]
                                                              usingBlock:^(NSNotification * _Nonnull note) {
                    [[MenuOverlayView sharedMenu] installOnKeyWindow];
                }];
            }
            """

            files = [
                ("Makefile", makefile),
                ("control", controlContent + "\n"),
                ("\(cleanName).plist", plistContent + "\n"),
                ("MenuOverlayView.h", overlayHeader + "\n"),
                ("MenuOverlayView.mm", overlayImpl + "\n"),
                ("Tweak.xm", tweakXM + "\n"),
                (".github/workflows/theos-build.yml", workflowYML)
            ]
        }

        let fm = FileManager.default
        for entry in files {
            let components = entry.relPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard let fileName = components.last else { continue }
            let parentDirs = Array(components.dropLast())
            guard let dest = Self.prepareSafeWorkspaceWriteTarget(
                workspaceRoot: root,
                relativeDirectories: parentDirs,
                fileName: fileName
            ) else {
                buildStatusText = "Từ chối ghi đè symlink hoặc đường dẫn không hợp lệ: \(entry.relPath)"
                continue
            }
            do {
                try entry.content.write(to: dest, atomically: true, encoding: .utf8)
                let destCanon = WorkspaceManager.canonicalPath(dest)
                if let tabIdx = workspace.openTabs.firstIndex(where: { WorkspaceManager.canonicalPath($0.fileURL) == destCanon }) {
                    workspace.openTabs[tabIdx].content = entry.content
                    workspace.openTabs[tabIdx].savedContent = entry.content
                }
                if !workspace.suppressOutboundSyncEvents {
                    workspace.onWorkspaceMutation?(.upsertFile(relativePath: entry.relPath, content: entry.content))
                }
            } catch {
                buildStatusText = "Không ghi được \(entry.relPath): \(error.localizedDescription)"
            }
        }
        workspace.reloadTree()
        workspace.onFileSavedOrChanged?()

        let primaryName = kind == .modMenuDylib ? "Tweak.xm" : "Tweak.x"
        let primaryURL = root.appendingPathComponent(primaryName)
        if fm.fileExists(atPath: primaryURL.path) {
            workspace.openFile(at: primaryURL)
            return primaryURL
        }
        return nil
    }
}
