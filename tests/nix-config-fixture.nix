{
  settings = {
    core = {
      visible-columns = 3;
      overview.sidebar-background = "#1a2b3c";
      overview.maximum-scale = 0.12345678901234568;
      layout = {
        inner-gap = 6;
        outer-gap = 0.0000004;
      };
      "border.corner-radius-overrides" = {
        "com.apple.Safari" = 12;
        "com.a\"b\\c" = 12.5;
      };
      panel = {
        width = 420;
        apps = [
          { bundle-identifier = "com.vivaldi.Vivaldi"; launch-argument = "--app=panel"; }
          { owner-name = "Slack Helper"; title-contains = "huddle"; }
          {
            bundle-identifier = "日本.app";
            owner-name = "A\nB";
            title-contains = "x\"y\\z\t#]";
            launch-argument = "a=b c";
          }
        ];
      };
    };
    binds = {
      "cmd+shift+h" = "move left";
      "cmd+q" = "none";
    };
    plugin = {
      # The fixture plugin reads a table: a list of attribute sets is one table per entry.
      fixture.pet = [
        { name = "reo"; kind = "cat"; }
        { name = "coal"; kind = "dog"; voice = "woof"; }
      ];
      "active-border" = {
        glow-color = "#7aa2f7";
        glow-radius = 12.0;
      };
      "agent-monitor".remote-hosts = [ "buildbox" "user@desktop" "a\"b" "c\\d" "e#f" "g]h" "line\nbreak" "日本" ];
      zen.width-fraction = 0.55;
      wallpaper.directory = "~/Pictures/Wall Papers \"quoted\" #tag\\slash";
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
    { name = "a key of the deleted kitty section"; path = "core.kitty"; settings = { core.kitty.command = "/x"; }; }
    { name = "a key of the deleted input section"; path = "core.input"; settings = { core.input.option-double-tap-argument = "--new-window"; }; }
    { name = "the panel's width out of range under the plugin's own name"; path = "plugin.panel.width"; settings = { plugin.panel.width = 100; }; }
    { name = "the panel's width out of range under its alias"; path = "core.panel.width"; settings = { core.panel.width = 100; }; }
    { name = "an unknown key of a panel slot under the plugin's own name"; path = "plugin.panel.app.\"[definition 1-entry 1]\".bundel-identifier"; settings = { plugin.panel.app = [ { bundel-identifier = "x"; } ]; }; }
  ];
  # Settings whose whole rendered text is pinned. A list of tables with no entry is no line: a key
  # `app = []` would be one the plugin did not read, an issue in the daemon.
  rendered = [
    { name = "no slot under the alias"; settings = { core.panel.apps = [ ]; }; text = ""; }
    { name = "no slot under the plugin's own name"; settings = { plugin.panel.app = [ ]; }; text = ""; }
    { name = "the width without a slot under the alias"; settings = { core.panel.width = 300; core.panel.apps = [ ]; }; text = "[panel]\nwidth = 300\n"; }
    { name = "an empty list of strings under a plugin the schema does not declare"; settings = { plugin."agent-monitor".remote-hosts = [ ]; }; text = "[plugin.agent-monitor]\nremote-hosts = []\n"; }
  ];
}
