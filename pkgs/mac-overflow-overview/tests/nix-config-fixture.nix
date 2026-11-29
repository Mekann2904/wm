{
  settings = {
    core = {
      visible-columns = 3;
      overview.sidebar-background = "#1a2b3c";
      layout = {
        inner-gap = 6;
        outer-gap = 12;
      };
      kitty = {
        command = "/Applications/kitty.app/Contents/MacOS/kitty";
        solid-black-threshold = 16;
      };
      "border.corner-radius-overrides" = {
        "com.apple.Safari" = 12;
      };
      panel = {
        width = 420;
        apps = [
          { bundle-identifier = "com.vivaldi.Vivaldi"; launch-argument = "--app=panel"; }
          { owner-name = "Slack Helper"; title-contains = "huddle"; }
        ];
      };
      zen.width-fraction = 0.55;
    };
    binds = {
      "cmd+shift+h" = "move left";
      "cmd+q" = "none";
    };
    plugin = {
      "agent-monitor".remote-hosts = [ "buildbox" "user@desktop" ];
      wallpaper.directory = "~/Pictures/Wall Papers";
      "caps-overlay" = {
        enabled = true;
        bundle-identifier = "com.vivaldi.Vivaldi";
        launch-argument = "--app=panel";
      };
    };
  };
  refused = [
    { name = "an unknown key"; path = "core.visible-column"; settings = { core.visible-column = 3; }; }
    { name = "a wrong type"; path = "core.visible-columns"; settings = { core.visible-columns = "x"; }; }
  ];
}
