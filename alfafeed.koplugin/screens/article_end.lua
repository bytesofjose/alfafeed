local AlfaFeed = ...

local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local FocusManager = require("ui/widget/focusmanager")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Screen = Device.screen
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local plugin_dir = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local modals = dofile(plugin_dir .. "/modals.lua")
local show_modal = modals.show_modal
local close_modal = modals.close_modal
local bold_modal_title = modals.bold_modal_title
local modal_row = modals.modal_row
local paths = dofile(plugin_dir .. "/../util/paths.lua")
local normalizePath = paths.normalizePath
local basename = paths.basename
local dirname = paths.dirname
local lower = paths.lower
local stripExt = paths.stripExt
local isNewsFile = paths.isNewsFile
local fileMtime = paths.fileMtime

local function oneLine(s)
    return tostring(s):gsub("%s+", " ")
end

local ActionsDialog = FocusManager:extend{}

function AlfaFeed:isNewsEpub(path)
    if not path then return false end
    if not lower(path):match("%.epub$") then return false end
    local dir = normalizePath(self.news_dir)
    if not dir then return false end
    return path:sub(1, #dir) == dir
end

function AlfaFeed:neighborArticlePaths(current)
    local dir = dirname(current) .. "/"
    local source = basename(dir:gsub("/+$", ""))
    if lfs.attributes(dir, "mode") ~= "directory" then return nil, nil end
    local entries = {}
    for entry in lfs.dir(dir) do
        if entry ~= "." and entry ~= ".." and isNewsFile(entry) then
            local full = dir .. entry
            if lfs.attributes(full, "mode") == "file" and self:itemMatchesFilter(source) then
                table.insert(entries, { path = full, title = stripExt(entry), mtime = fileMtime(full) })
            end
        end
    end
    table.sort(entries, function(a, b)
        if (a.mtime or 0) ~= (b.mtime or 0) then return (a.mtime or 0) > (b.mtime or 0) end
        return lower(a.title) < lower(b.title)
    end)
    for idx_, it in ipairs(entries) do
        if it.path == current then
            local nxt = entries[idx_ + 1] or entries[1]
            local prv = entries[idx_ - 1] or entries[#entries]
            if nxt and nxt.path == current then nxt = nil end
            if prv and prv.path == current then prv = nil end
            return prv and prv.path or nil, nxt and nxt.path or nil
        end
    end
    return nil, nil
end

function AlfaFeed:nextArticlePath(current)
    local _, nxt = self:neighborArticlePaths(current)
    return nxt
end

function AlfaFeed:prevArticlePath(current)
    local prv = self:neighborArticlePaths(current)
    return prv
end

function AlfaFeed:backToNewsList()
    self:closeEndDocumentWidgets()
    self:open()
    local ReaderUI = require("apps/reader/readerui")
    local reader = ReaderUI.instance
    if reader then UIManager:close(reader) end
end

function AlfaFeed:closeEndDocumentWidgets()
    local stack = UIManager._window_stack
    if type(stack) == "table" then
        for idx_ = #stack, 1, -1 do
            local entry = stack[idx_]
            local widget = entry and (entry.widget or entry)
            local is_finish = widget and (widget.name == "end_document" or widget.name == "zen_end_book")
            if is_finish and widget ~= self.eoa_dialog then UIManager:close(widget) end
        end
        return
    end
    for _ = 1, 5 do
        local top = UIManager:getTopmostVisibleWidget()
        local is_finish = top and (top.name == "end_document" or top.name == "zen_end_book")
        if not is_finish or top == self.eoa_dialog then break end
        UIManager:close(top)
    end
end

function AlfaFeed:showEndOfArticleDialog(current, prev_path, next_path)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local function closeDialog()
        if dialog then close_modal(dialog) end
    end
    dialog = ButtonDialog:new{
        name = "zen_end_book",
        _added_widgets = {
            bold_modal_title(T(_("End of article\n%1"), oneLine(BD.filename(basename(current))))),
        },
        buttons = {
            {
                {
                    text = _("Previous article"),
                    enabled = prev_path ~= nil,
                    callback = function()
                        closeDialog()
                        self:closeEndDocumentWidgets()
                        self:closeScreen()
                        self:openArticle(prev_path)
                    end,
                },
                {
                    text = _("Next article"),
                    enabled = next_path ~= nil,
                    callback = function()
                        closeDialog()
                        self:closeEndDocumentWidgets()
                        self:closeScreen()
                        self:openArticle(next_path)
                    end,
                },
            },
            { { text = _("Back to AlfaFeed"), callback = function() closeDialog(); self:backToNewsList() end } },
            { { text = _("Close"), callback = function() closeDialog(); self:backToNewsList() end } },
        },
    }
    self.eoa_dialog = dialog
    show_modal(dialog)
    return dialog
end

function AlfaFeed:onEndOfBook()
    local document = self.ui and self.ui.document
    if not document or not self:isNewsEpub(document.file) then return end
    local current = document.file
    local prev_path, next_path = self:neighborArticlePaths(current)
    self:closeEndDocumentWidgets()
    self:showEndOfArticleDialog(current, prev_path, next_path)
    UIManager:nextTick(function()
        self:closeEndDocumentWidgets()
    end)
    return true
end

function AlfaFeed:openArticle(path)
    if not path then return end
    logger.dbg("AlfaFeed open article:", path)
    self:_markArticleOpened(path)
    local sync_plugin = self:loadSyncPlugin()
    if sync_plugin then
        sync_plugin:queue_read_mark_for_path(path, self.news_dir)
        UIManager:nextTick(function()
            local flusher = self:loadSyncPlugin()
            if flusher then
                flusher:_flush_read_marks()
            end
        end)
    end
    self:closeScreen()
    local ReaderUI = require("apps/reader/readerui")
    ReaderUI:showReader(path)
end

function AlfaFeed:openFolderInFM(path)
    if not path then return end
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then
        FileManager.instance:reinit(path)
    else
        FileManager:showFiles(path)
    end
end

function AlfaFeed:showArticleActions(path, title)
    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    local dialog_w = math.floor(math.min(screen_w, screen_h) * 0.9)
    local frame_padding = Size.padding.large
    local frame_border = Size.border.window or 2
    local row_w = dialog_w - 2 * frame_padding - 2 * frame_border
    local sep_h = Screen:scaleBySize(2)
    local pair_w = math.floor((row_w - sep_h) / 2)
    local dialog
    local function closeDialog()
        if dialog then close_modal(dialog) end
    end
    local function sep(color)
        return LineWidget:new{
            dimen = Geom:new{ w = row_w, h = sep_h },
            background = color,
        }
    end
    local open_row = modal_row("book.opened", _("Open"), pair_w, function()
        closeDialog()
        self:openArticle(path)
    end)
    local delete_row = modal_row("cancel", _("Delete"), pair_w, function()
        closeDialog()
        self:confirmDelete(path)
    end)
    local fm_row = modal_row("appbar.filebrowser", _("Show in file manager"), row_w, function()
        closeDialog()
        self:openFolderInFM(dirname(path) .. "/")
    end)
    local cancel_row = modal_row("close", _("Cancel"), row_w, function()
        closeDialog()
    end)
    local frame = FrameContainer:new{
        padding = frame_padding,
        bordersize = frame_border,
        radius = Size.radius.window,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            bold_modal_title(oneLine(title or basename(path)), row_w),
            sep(Blitbuffer.COLOR_GRAY),
            HorizontalGroup:new{
                open_row,
                LineWidget:new{
                    dimen = Geom:new{ w = sep_h, h = Size.item.height_large },
                    background = Blitbuffer.COLOR_LIGHT_GRAY,
                },
                delete_row,
            },
            sep(Blitbuffer.COLOR_LIGHT_GRAY),
            fm_row,
            sep(Blitbuffer.COLOR_LIGHT_GRAY),
            cancel_row,
        },
    }
    local fullscreen = Geom:new{ x = 0, y = 0, w = screen_w, h = screen_h }
    dialog = ActionsDialog:new{
        dimen = fullscreen,
        ges_events = {
            TapClose = {
                GestureRange:new{ ges = "tap", range = fullscreen },
            },
        },
        CenterContainer:new{
            dimen = fullscreen,
            frame,
        },
    }
    dialog.layout = { { open_row, delete_row }, { fm_row }, { cancel_row } }
    if Device:hasKeys() then
        dialog.key_events = dialog.key_events or {}
        dialog.key_events.Close = { { Device.input.group.Back } }
    end
    dialog.onClose = function()
        closeDialog()
        return true
    end
    dialog.onTapClose = function(_, _, ges)
        if ges and ges.pos and frame.dimen and frame.dimen:contains(ges.pos) then
            return true
        end
        closeDialog()
        return true
    end
    show_modal(dialog)
    return true
end

function AlfaFeed:confirmDelete(path)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    dialog = ButtonDialog:new{
        _added_widgets = {
            bold_modal_title(_("Delete this article?")),
            VerticalSpan:new{ width = Size.padding.default },
            TextBoxWidget:new{
                text = oneLine(BD.filename(basename(path))),
                width = math.floor(math.min(Screen:getWidth(), Screen:getHeight()) * 2 / 3),
                face = Font:getFace("infofont"),
            },
        },
        buttons = {
            {
                { text = _("Cancel"), callback = function()
                    close_modal(dialog)
                end },
                { text = _("Delete"), is_enter_default = true, callback = function()
                    close_modal(dialog)
                    local ok, err = os.remove(path)
                    if ok then
                        UIManager:show(InfoMessage:new{ text = _("Deleted."), timeout = 2 })
                        self:refresh()
                    else
                        UIManager:show(InfoMessage:new{ text = T(_("Delete failed: %1"), tostring(err)) })
                    end
                end },
            },
        },
    }
    show_modal(dialog)
end

return AlfaFeed
