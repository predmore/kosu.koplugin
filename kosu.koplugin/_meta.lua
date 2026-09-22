local _ = require("gettext")

-- PluginLoader names the plugin from the directory (`kosu.koplugin` -> kosu).
-- A `name` field here is ignored and logs a deprecation warning.
-- `version` stays a quoted string, identical to kosu/version.lua. Storefront
-- and the App Store read this file as text and do not execute it.
return {
    fullname = _("Kosu"),
    description = _([[Read manga from a Suwayomi server. Pages stream from the server, stay cached for offline reading, and reading progress syncs back.]]),
    version = "0.1.0",
}
