{ lib }:
let
  inherit (lib) concatLists concatStringsSep imap0 mapAttrsToList;
  schema = import ./wm-settings.nix { inherit lib; };
  parts = [ "core" "binds" "plugin" ];
  typeName = (import ./wm-arguments.nix { inherit lib; }).typeName;
  # The grammar of the file is a line per `key = value`, a section header per name, and
  # values as JSON: a string, a number, a boolean or an array of strings. The daemon's
  # parser (Config.swift) decodes strings and arrays as JSON, so a newline, a quote, a
  # backslash, a tab and a `#` inside a string survive the trip. nix prints a float through
  # toJSON in its shortest form that reads back as the same double; toString would cut
  # 0.0000004 to 0.000000. A string keeps the store references it carries.
  json = builtins.toJSON;
  key = name: if builtins.match "[A-Za-z0-9_-]+" name != null then name else json name;
  value =
    path: value:
    if builtins.isBool value || builtins.isInt value || builtins.isFloat value || builtins.isString value then json value
    # A path goes into the store and the file names it there, so the asset is read without
    # the checkout and stays in the package's closure. A plain string is copied nowhere.
    else if builtins.isPath value then json "${value}"
    else if builtins.isList value then
      "[" + concatStringsSep ", " (imap0 (
        index: item:
        if builtins.isString item then json item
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
        if builtins.isString command then "${key chord} = ${json command}"
        else throw "${path}.${key chord} is ${typeName command}; the command of a binding is a string"
      ) binds)
    else throw "${path} is ${typeName binds}; binds is an attribute set of chord text to command text";
  # A plugin's table holds keys, and tables: an attribute set is one table, `[plugin.<name>.<table>]`,
  # and a list of attribute sets is one per entry, `[plugin.<name>.<table>.<n>]` from 1, in order.
  # A table holds keys only.
  tableList = value: builtins.isList value && value != [ ] && builtins.all builtins.isAttrs value;
  pluginTable =
    path: header: keys:
    let
      entries = mapAttrsToList (name: value: { inherit name value; }) keys;
      plain = builtins.filter (entry: !builtins.isAttrs entry.value && !tableList entry.value) entries;
      tables = builtins.filter (entry: builtins.isAttrs entry.value || tableList entry.value) entries;
      blockOf = table: index: slot:
        let
          number = toString (index + 1);
          place = "${header}.${table}.${number}";
        in
        if builtins.isAttrs slot then section "${path}.${table}.${number}" place slot
        else throw "${path}.${table}[${toString index}] is ${typeName slot}; a list of tables holds attribute sets";
    in
    optBlock "[${header}]\n" (map (entry: line path entry.name entry.value) plain)
    ++ concatLists (map (entry:
      if builtins.isAttrs entry.value then section "${path}.${entry.name}" "${header}.${entry.name}" entry.value
      else concatLists (imap0 (blockOf entry.name) entry.value)
    ) tables);
  plugin =
    path: plugin:
    if builtins.isAttrs plugin then
      concatLists (mapAttrsToList (
        name: keys:
        if builtins.isAttrs keys then pluginTable "${path}.${name}" "plugin.${name}" keys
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
  inherit typeName;
  toConfigText = settings:
    if !builtins.isAttrs settings then
      throw "settings is ${typeName settings}; it is an attribute set of core, binds and plugin"
    else
      let evaluated = schema.extendModules { modules = [ { config = settings; } ]; }; in
      builtins.deepSeq evaluated.config (concatStringsSep "\n" (concatLists (map (
        name: if settings ? ${name} then render.${name} settings.${name} else [ ]
      ) parts)));
}
