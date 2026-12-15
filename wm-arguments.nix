# The arguments a profile takes, checked once for every entry: wm-profile.nix for a
# deployment, wm-build.nix for a direct call. A bad argument stops the evaluation
# with the argument's name in the message; nothing waits for a build. The content
# of `settings` is checked where it is rendered (wm-config.nix, wm-settings.nix).
#
# `barHost` is the third thing a selection decides, beside the plugin products: whether the build
# links the status-bar host and `wm bar` is a command. Unset, the rule that has always held:
# a non-empty selection hosts the bar. `false` links no host and refuses what needs it: a
# selected plugin with a bar half, or a settings section of one. `true` asks for the host and
# refuses a selection that gives it nothing to show. It is not named `bar`: `pkgs.bar` is a
# package, and callPackage fills an argument of that name from pkgs. The half a plugin's
# manifest names is read here for a directory of plugins/ and for a path; a derivation's
# manifest is read by the build, which refuses a bar half beside WM_BAR=0, so that half is
# unknown here.
{ lib }:
let
  inherit (lib) attrNames elem filter filterAttrs findFirst head length toLower;
  identifier = name: builtins.match "[A-Za-z_][A-Za-z0-9_]*" name != null;
  typeName =
    value:
    if value == null then "null"
    else if builtins.isFunction value then "a function"
    else if builtins.isBool value then "a boolean"
    else if builtins.isInt value then "an integer"
    else if builtins.isFloat value then "a float"
    else if builtins.isString value then "a string"
    else if builtins.isPath value then "a path"
    else if builtins.isList value then "a list"
    else if builtins.isAttrs value then "an attribute set"
    else "a value of another nix type";
  # Whether a plugin's manifest names a bar half: true, false, or null when the manifest is not
  # read here (a derivation, a missing or malformed file, an entry without `bar`).
  barHalf = source:
    let
      file = source + "/plugin.json";
      parsed = builtins.tryEval (builtins.fromJSON (builtins.readFile file));
    in
      if !builtins.isPath source || !builtins.pathExists file then null
      else if parsed.success && builtins.isAttrs parsed.value && parsed.value ? entry.bar
      then parsed.value.entry.bar != null
      else null;
  # `BarClock` to the selection and `bar-clock` to the settings: one name without case or hyphens.
  key = name: toLower (builtins.replaceStrings [ "-" ] [ "" ] name);
  firstIndex = list: predicate: findFirst (index: predicate (builtins.elemAt list index)) null
    (builtins.genList (i: i) (length list));
in
{
  inherit typeName;
  check =
    { plugins ? null
    , pluginSources ? { }
    , settings ? null
    , barHost ? null
    }:
    let
      external = attrNames pluginSources;
      builtInPlugins = attrNames (filterAttrs (_: kind: kind == "directory") (builtins.readDir ./plugins));
      selected = if plugins == null then builtInPlugins ++ external else plugins;
      chosen = if plugins == null then [ ] else plugins;
      occurrences = name: length (filter (other: other == name) chosen);
      notString = firstIndex chosen (name: !builtins.isString name);
      duplicates = filter (name: occurrences name > 1) chosen;
      unknown = filter (name: builtins.isString name && !elem name builtInPlugins && !elem name external) chosen;
      unselected = filter (name: !elem name chosen) external;
      colliding = filter (name: elem name builtInPlugins) external;
      sourceOf = name: if elem name external then pluginSources.${name} else ./plugins/${name};
      halves = map (name: { inherit name; bar = barHalf (sourceOf name); }) selected;
      withBar = filter (half: half.bar == true) halves;
      unread = filter (half: half.bar == null) halves;
      known = map (name: { inherit name; bar = barHalf (sourceOf name); }) (builtInPlugins ++ external);
      pluginSettings =
        if settings != null && builtins.isAttrs settings && settings ? plugin && builtins.isAttrs settings.plugin
        then attrNames settings.plugin
        else [ ];
      barSettings = filter (name: builtins.any (half: half.bar == true && key half.name == key name) known) pluginSettings;
    in
    assert plugins == null || builtins.isList plugins
      || throw "plugins is ${typeName plugins}; it is null for every plugin, or a list of plugin names";
    assert notString == null
      || throw "plugins[${toString notString}] is ${typeName (builtins.elemAt chosen notString)}; a plugin is named by a string";
    assert unknown == [ ]
      || throw "plugins names ${head unknown}, which is neither a directory of plugins/ nor a name of pluginSources";
    assert duplicates == [ ] || throw "plugins names ${head duplicates} twice";
    assert builtins.isAttrs pluginSources
      || throw "pluginSources is ${typeName pluginSources}; it is an attribute set of plugin name to directory";
    assert builtins.all (name: identifier name) external
      || throw "pluginSources name '${findFirst (name: !identifier name) null external}' is not a Swift identifier";
    assert builtins.all (source: builtins.isPath source || lib.isDerivation source) (builtins.attrValues pluginSources)
      || throw "pluginSources.${findFirst (name: !builtins.isPath pluginSources.${name} && !lib.isDerivation pluginSources.${name}) null external} is neither a path nor a derivation";
    assert colliding == [ ]
      || throw "plugin ${head colliding} exists as both a built-in and an external source";
    assert plugins == null || unselected == [ ]
      || throw "pluginSources names ${head unselected}, which is not in plugins";
    assert settings == null || builtins.isAttrs settings
      || throw "settings is ${typeName settings}; it is an attribute set of core, binds and plugin, or null for no configuration";
    assert barHost == null || builtins.isBool barHost
      || throw "barHost is ${typeName barHost}; it is null, true or false";
    assert barHost != false || withBar == [ ]
      || throw "barHost is false and plugins names ${(head withBar).name}, which has a bar half; leave barHost unset or deselect it";
    assert barHost != true || withBar != [ ] || unread != [ ]
      || throw "barHost is true and no selected plugin has a bar half; leave barHost unset or select one that has it";
    assert barHost != false || barSettings == [ ]
      || throw "barHost is false and settings.plugin.${head barSettings} configures a plugin with a bar half; leave barHost unset or drop the section";
    # What the build and the renderer consume: forcing any of it runs the checks above.
    {
      inherit external selected;
      sources = pluginSources;
      inherit settings;
      barEnabled = if barHost == null then selected != [ ] else barHost;
      # For the deployment, beside the build: the selected plugins with a bar half, and those whose
      # half is not read here (a derivation's manifest is read by the build).
      barHalves = map (half: half.name) withBar;
      barUnread = map (half: half.name) unread;
    };
}
