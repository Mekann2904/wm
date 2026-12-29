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
      # A section under `core` that schema.sectionAliases names is a plugin's section as a file
      # wrote it before the plugin read its own: `[<alias>]` and its tables, with the alias's
      # `tables` naming each list as that spelling did.
      aliased = entry:
        let aliases = builtins.filter (alias: alias.name == entry.name) schema.sectionAliases; in
        if entry.name == "window" then pluginTable "${path}.window" "window" "window" entry.v
        else if aliases == [ ] then section "${path}.${entry.name}" entry.name entry.v
        else
          let
            alias = builtins.head aliases;
            # The alias's lists keep the names of the older spelling: `apps` is the table `app`.
            keys = builtins.listToAttrs (mapAttrsToList (
              name: value: { name = if alias.lists ? ${name} then alias.lists.${name} else name; inherit value; }
            ) entry.v);
          in pluginTable "${path}.${entry.name}" entry.name alias.own keys;
      sections = map aliased rest;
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
  # A plugin's section holds keys, and tables: an attribute set is one table, `[plugin.<name>.<table>]`,
  # and a list of attribute sets is one per entry, `[plugin.<name>.<table>.<n>]` from 1, in order.
  # A table holds keys only. A list with no entry is a list of tables, and no line, when
  # schema.tables names the key; a key the plugin did not read would be an issue in the daemon.
  # Any other empty list is a plain list of strings. `own` is the section's name under the plugin.
  pluginTable =
    path: header: own: keys:
    let
      isTable = entry: builtins.isAttrs entry.value
        || (builtins.isList entry.value && (entry.value != [ ] || builtins.elem "${own}.${entry.name}" schema.tables)
          && builtins.all builtins.isAttrs entry.value);
      entries = mapAttrsToList (name: value: { inherit name value; }) keys;
      plain = builtins.filter (entry: !isTable entry) entries;
      tables = builtins.filter isTable entries;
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
        if builtins.isAttrs keys then pluginTable "${path}.${name}" "plugin.${name}" "plugin.${name}" keys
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
