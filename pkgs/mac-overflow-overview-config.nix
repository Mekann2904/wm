{ lib }:
let
  inherit (lib) concatLists concatStringsSep imap0 mapAttrsToList;
  inherit (lib.strings) escape;
  parts = [ "core" "binds" "plugin" ];
  quote = text: "\"" + escape [ "\\" "\"" ] text + "\"";
  key = name: if builtins.match "[A-Za-z0-9_-]+" name != null then name else quote name;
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
  value =
    path: value:
    if builtins.isBool value then if value then "true" else "false"
    else if builtins.isInt value || builtins.isFloat value then toString value
    else if builtins.isString value then quote value
    else if builtins.isPath value then quote (toString value)
    else if builtins.isList value then
      "[" + concatStringsSep ", " (imap0 (
        index: item:
        if builtins.isString item then quote item
        else throw "${path}[${toString index}] is ${typeName item}; a list holds strings"
      ) value) + "]"
    else throw "${path} is ${typeName value}; a value is a boolean, a number, a string, a path or a list of strings";
  line = path: name: v: "${key name} = ${value "${path}.${key name}" v}";
  keyLines = path: keys: mapAttrsToList (line path) keys;
  block = header: lines: [ (header + concatStringsSep "" (map (l: l + "\n") lines)) ];
  optBlock = header: lines: if lines == [ ] then [ ] else block header lines;
  section = path: name: keys: block "[${name}]\n" (keyLines path keys);
  slots =
    path: apps:
    concatLists (imap0 (
      index: slot:
      let name = toString (index + 1); in
      if builtins.isAttrs slot then section "${path}.${name}" "panel.app.${name}" slot
      else throw "${path}.${name} is ${typeName slot}; panel.apps is a list of attribute sets"
    ) apps);
  panel =
    path: keys:
    let rest = removeAttrs keys [ "apps" ]; in
    optBlock "[panel]\n" (keyLines path rest)
    ++ (
      if keys ? apps then
        if builtins.isList keys.apps then slots "${path}.apps" keys.apps
        else throw "${path}.apps is ${typeName keys.apps}; panel.apps is a list of attribute sets"
      else [ ]
    );
  core =
    path: core:
    if !builtins.isAttrs core then
      throw "${path} is ${typeName core}; core is an attribute set of sections and of the root keys written directly under it"
    else
    let
      entries = mapAttrsToList (name: v: { inherit name v; }) core;
      root = builtins.filter (entry: !builtins.isAttrs entry.v) entries;
      rest = builtins.filter (entry: builtins.isAttrs entry.v) entries;
      rootLines = map (
        entry:
        if builtins.isInt entry.v || builtins.isFloat entry.v then "${key entry.name} = ${toString entry.v}"
        else throw "${path}.${entry.name} is ${typeName entry.v}; a value directly under core is a root key, and the root section holds numbers only"
      ) root;
      sections = map (
        entry:
        if entry.name == "panel" then panel "${path}.${entry.name}" entry.v
        else section "${path}.${entry.name}" entry.name entry.v
      ) rest;
    in
    optBlock "" rootLines ++ concatLists sections;
  binds =
    path: binds:
    if builtins.isAttrs binds then
      optBlock "[binds]\n" (mapAttrsToList (
        chord: command:
        if builtins.isString command then "${key chord} = ${quote command}"
        else throw "${path}.${key chord} is ${typeName command}; the command of a binding is a string"
      ) binds)
    else throw "${path} is ${typeName binds}; binds is an attribute set of chord text to command text";
  plugin =
    path: plugin:
    if builtins.isAttrs plugin then
      concatLists (mapAttrsToList (
        name: keys:
        if builtins.isAttrs keys then optBlock "[plugin.${name}]\n" (keyLines "${path}.${name}" keys)
        else throw "${path}.${name} is ${typeName keys}; the settings of a plugin are an attribute set of keys"
      ) plugin)
    else throw "${path} is ${typeName plugin}; plugin is an attribute set of plugin name to the keys of that plugin";
  render = {
    core = core "settings.core";
    binds = binds "settings.binds";
    plugin = plugin "settings.plugin";
  };
in
{
  toConfigText = settings:
    let
      names = builtins.attrNames settings;
      unknown = builtins.filter (name: !builtins.elem name parts) names;
      blocks = concatLists (map (
        name:
        if builtins.elem name names then
          if settings.${name} == null then throw "settings.${name} is null; leave the part out instead" else render.${name} settings.${name}
        else [ ]
      ) parts);
    in
    if !builtins.isAttrs settings then throw "settings is ${typeName settings}; it is an attribute set of core, binds and plugin"
    else if unknown != [ ] then throw "settings.${builtins.head unknown} is not one of core, binds, plugin"
    else concatStringsSep "\n" blocks;
}
