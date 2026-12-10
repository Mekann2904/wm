# The arguments a profile takes, checked once for every entry: wm-profile.nix for a
# deployment, wm-build.nix for a direct call. A bad argument stops the evaluation
# with the argument's name in the message; nothing waits for a build. The content
# of `settings` is checked where it is rendered (wm-config.nix, wm-settings.nix).
{ lib }:
let
  inherit (lib) attrNames elem filter filterAttrs findFirst head length;
  identifier = name: builtins.match "[A-Za-z_][A-Za-z0-9_]*" name != null;
  framework = name: builtins.match "[A-Za-z0-9_+.]+" name != null;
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
  firstIndex = list: predicate: findFirst (index: predicate (builtins.elemAt list index)) null
    (builtins.genList (i: i) (length list));
in
{
  inherit typeName;
  check =
    { plugins ? null
    , pluginSources ? { }
    , extraFrameworks ? [ ]
    , settings ? null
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
      badFramework = firstIndex extraFrameworks (name: !builtins.isString name || !framework name);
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
    assert builtins.isList extraFrameworks
      || throw "extraFrameworks is ${typeName extraFrameworks}; it is a list of framework names";
    assert badFramework == null
      || throw "extraFrameworks[${toString badFramework}] is ${
        let named = builtins.elemAt extraFrameworks badFramework; in
        if builtins.isString named then "'${named}'; a framework is one name"
        else "${typeName named}; a framework is named by a string"}";
    assert settings == null || builtins.isAttrs settings
      || throw "settings is ${typeName settings}; it is an attribute set of core, binds and plugin, or null for no configuration";
    # What the build and the renderer consume: forcing any of it runs the checks above.
    {
      inherit external selected;
      sources = pluginSources;
      frameworks = extraFrameworks;
      inherit settings;
    };
}
