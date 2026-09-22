local _ = require("gettext")

-- PluginLoader names the plugin from the directory (`kosu.koplugin` -> kosu).
-- A `name` field here is ignored and logs a deprecation warning.
return {
    fullname = _("Kosu"),
    description = _([[Read manga from a Suwayomi server. Pages stream from the server, stay cached for offline reading, and reading progress syncs back.]]),
}
