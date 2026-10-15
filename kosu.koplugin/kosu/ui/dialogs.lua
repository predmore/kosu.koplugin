local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template

local Dialogs = {}

local MESSAGES = {
    no_server = _("Add a Suwayomi server first."),
    network = _("Could not reach the Suwayomi server."),
    unauthorized = _("The server rejected these credentials."),
    http = _("The server returned an unexpected response."),
    graphql = _("The server could not complete that request."),
    bad_json = _("The server sent a response Kosu could not read."),
    source_failed = _("The manga's source site did not answer the server. Try again later."),
    invalid_url = _("Enter a full server URL, including http:// or https://."),
    bad_auth_mode = _("That login type is not supported."),
    missing_username = _("Enter a username."),
    missing_password = _("Enter a password."),
    bad_server = _("That server entry is not valid."),
    bad_id = _("That id cannot be used."),
    no_pages = _("This chapter has no pages yet."),
    missing_page = _("That page is not saved on this device, and the server could not be reached."),
    simple_login_failed = _("Simple login failed. Check the username and password."),
    no_progress = _("No chapter has been opened yet."),
    not_cached = _("That chapter is not saved on this device, and the server could not be reached."),
    not_cached_title = _("No saved chapters for this title, and the server could not be reached."),
}

function Dialogs.text(code, detail)
    local base = MESSAGES[code] or _("Something went wrong.")
    if type(detail) == "string" and detail ~= "" and #detail <= 180 and not detail:find("\n") then
        if code == "graphql" or code == "http" or code == "network" or code == "simple_login_failed" then
            return base .. "\n" .. detail
        end
    end
    return base
end

function Dialogs.message(text)
    UIManager:show(InfoMessage:new{
        text = text,
    })
end

function Dialogs.error(code, detail)
    Dialogs.message(Dialogs.text(code, detail))
end

function Dialogs.confirm(text, ok_text, callback)
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = ok_text,
        ok_callback = callback,
    })
end

function Dialogs.template(pattern, ...)
    return T(pattern, ...)
end

-- Paint a short status line before a blocking network call. KOReader does not
-- redraw until the UI loop resumes, so force a repaint while it is up.
function Dialogs.busy(text, action)
    local widget = InfoMessage:new{ text = text }
    UIManager:show(widget)
    UIManager:setDirty(widget, "full")
    if UIManager.forceRePaint then
        UIManager:forceRePaint()
    end
    local ok, a, b, c = pcall(action)
    UIManager:close(widget)
    if not ok then
        Dialogs.message(tostring(a))
        return nil, "error", tostring(a)
    end
    return a, b, c
end

return Dialogs
