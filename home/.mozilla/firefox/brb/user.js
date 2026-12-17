// Read at every start; overrides the settings it names. The rest is yours.

// Our styles live in chrome/
user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
user_pref("svg.context-properties.content.enabled", true);

// Dark everywhere, system dialogs
user_pref("browser.theme.toolbar-theme", 0);
user_pref("browser.theme.content-theme", 0);
user_pref("browser.in-content.dark-mode", true);
user_pref("layout.css.prefers-color-scheme.content-override", 0);
user_pref("ui.systemUsesDarkTheme", 1);
user_pref("widget.use-xdg-desktop-portal.file-picker", 1);
user_pref("widget.use-xdg-desktop-portal.settings", 1);

// niri manages the window: no buttons
user_pref("browser.tabs.inTitlebar", 1);
user_pref("browser.uidensity", 1);
user_pref("browser.compactmode.show", true);

// Fonts
user_pref("font.name.sans-serif.x-western", "Google Sans Flex");
user_pref("font.name.sans-serif.x-cyrillic", "Google Sans Flex");
user_pref("font.name.monospace.x-western", "JetBrainsMono Nerd Font");
user_pref("font.name.monospace.x-cyrillic", "JetBrainsMono Nerd Font");
user_pref("font.name-list.emoji", "Twemoji");

// The GPU decodes video (nvidia-vaapi-driver)
user_pref("media.ffmpeg.vaapi.enabled", true);
user_pref("media.hardware-video-decoding.force-enabled", true);
user_pref("media.rdd-ffmpeg.enabled", true);
user_pref("widget.dmabuf.force-enabled", true);
user_pref("gfx.webrender.all", true);

// Quiet
user_pref("browser.aboutwelcome.enabled", false);
user_pref("trailhead.firstrun.didSeeAboutWelcome", true);
user_pref("browser.startup.homepage_override.mstone", "ignore");
// Your tabs come back by themselves: no "Open previous tabs?" bar
user_pref("browser.startup.page", 3);
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.newtabpage.activity-stream.showSponsored", false);
user_pref("browser.newtabpage.activity-stream.showSponsoredTopSites", false);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("app.normandy.enabled", false);
user_pref("browser.newtabpage.activity-stream.showWeather", false);
user_pref("browser.newtabpage.activity-stream.widgets.enabled", false);
user_pref("browser.newtabpage.activity-stream.feeds.topsites", false);
user_pref("browser.newtabpage.activity-stream.showSearch", false);
user_pref("browser.newtabpage.activity-stream.hideLogo", true);
user_pref("browser.toolbars.bookmarks.visibility", "never");
