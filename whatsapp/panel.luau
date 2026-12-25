--!nonstrict

local BASE = "http://127.0.0.1:8080"

local chats = {}
local selected = 1
local view = "list"
local activeJid = nil
local draft = ""
local composerGen = 0
local scrollRev = 0
local status = ""
local busy = false
local open = false
local refreshing = false
local lastThreadMsgId = nil
local selectedMsg = 1
local threadStickBottom = true

local function pressedTrue(pressed)
    return pressed == true or pressed == "true"
end

local function clampIndex(i)
    if #chats == 0 then
        return 1
    end
    return math.clamp(i, 1, #chats)
end

local function findChat(jid)
    if not jid then
        return nil, nil
    end
    for i, chat in ipairs(chats) do
        if chat.jid == jid then
            return i, chat
        end
    end
    return nil, nil
end

local function chatName(chat)
    local name = chat and chat.name
    if type(name) == "string" and name ~= "" then
        return name
    end
    return chat and chat.jid or "Unknown"
end

local function oneLine(text, maxLen)
    local s = string.gsub(tostring(text or ""), "[\r\n\t]+", " ")
    if #s > maxLen then
        return string.sub(s, 1, maxLen - 1) .. "…"
    end
    return s
end

local function preview(chat)
    local messages = chat and chat.messages
    if type(messages) ~= "table" or #messages == 0 then
        return ""
    end
    return oneLine(messages[#messages].text, 64)
end

local function lastMessageId(chat)
    local messages = chat and chat.messages
    if type(messages) ~= "table" or #messages == 0 then
        return nil
    end
    return messages[#messages].id
end

local function timeLabel(ts)
    if type(ts) ~= "number" or ts <= 0 then
        return ""
    end
    return os.date("%H:%M", ts)
end

local function render()
    if not open then
        return
    end

    local backButton = nil
    if view == "thread" then
        backButton = ui.button({
            glyph = "arrow-left",
            glyphSize = 14,
            variant = "ghost",
            controlSize = "sm",
            tooltip = "Back (Ctrl+H)",
            onClick = function()
                backToList()
            end,
        })
    end

    local titleText = "WhatsApp"
    if view == "thread" then
        local _, chat = findChat(activeJid)
        titleText = chatName(chat)
    end

    local header = ui.row({
        paddingH = 12,
        paddingV = 8,
        gap = 8,
        align = "center",
    }, {
        backButton,
        ui.label({
            text = titleText,
            fontSize = 15,
            fontWeight = "bold",
            color = "primary",
            maxLines = 1,
            flexGrow = 1,
        }),
        ui.button({
            glyph = "refresh",
            glyphSize = 14,
            variant = "ghost",
            controlSize = "sm",
            tooltip = "Refresh (Ctrl+R)",
            onClick = function()
                fetchChats()
            end,
        }),
    })

    local divider = ui.separator({ thickness = 1, color = "outline_variant" })
    local footerText = status
    if footerText == "" then
        if view == "list" then
            footerText = "j/k chats   l/↵ open   Ctrl+R refresh   Esc close"
        else
            footerText = "Ctrl+H back   Ctrl+K/J scroll   ↵ send   Esc close"
        end
    end
    local footer = ui.row({ paddingH = 12, paddingV = 6 }, {
        ui.label({
            text = footerText,
            fontSize = 11,
            color = "on_surface_variant",
            maxLines = 1,
        }),
    })

    if view == "thread" then
        local _, chat = findChat(activeJid)
        if not chat then
            view = "list"
            activeJid = nil
            render()
            return
        end

        local rows = {}
        local messages = chat.messages or {}
        for i, msg in ipairs(messages) do
            local isMe = msg.from_me == true
            table.insert(rows, ui.column({
                key = "msg-" .. i,
                align = isMe and "end" or "start",
                paddingH = 10,
                paddingV = 6,
                radius = 10,
                gap = 2,
                fill = isMe and "primary_container" or "surface_container_high",
            }, {
                ui.label({
                    text = tostring(msg.text or ""),
                    maxLines = 12,
                    color = isMe and "on_primary_container" or "on_surface",
                }),
                ui.label({
                    text = timeLabel(msg.ts),
                    fontSize = 10,
                    color = "on_surface_variant",
                    visible = msg.ts ~= nil,
                }),
            }))
        end

        if #rows == 0 then
            table.insert(rows, ui.row({ padding = 16 }, {
                ui.label({
                    text = "No messages yet",
                    fontSize = 12,
                    color = "on_surface_variant",
                }),
            }))
        end

        local scrollOpts = {
            flexGrow = 1,
            paddingH = 8,
            paddingV = 6,
            gap = 6,
            revealKey = "msg-" .. selectedMsg,
        }
        if threadStickBottom then
            scrollOpts.stickToBottom = true
            scrollOpts.scrollToBottomRev = scrollRev
        end

        panel.render(ui.column({ flexGrow = 1, gap = 4 }, {
            header,
            divider,
            ui.scroll(scrollOpts, rows),
            ui.row({
                paddingH = 8,
                paddingV = 6,
                gap = 6,
                align = "center",
            }, {
                ui.input({
                    key = "composer-" .. composerGen,
                    value = "",
                    placeholder = "Reply…",
                    focus = true,
                    flexGrow = 1,
                    submitOnEnter = true,
                    onChange = function(text)
                        draft = text
                    end,
                    onSubmit = function(text)
                        sendMessage(text)
                    end,
                }),
                ui.button({
                    text = "Send",
                    variant = "primary",
                    enabled = not busy,
                    controlSize = "md",
                    onClick = function()
                        sendMessage(draft)
                    end,
                }),
            }),
            footer,
        }))
        return
    end

    local rows = {}
    if #chats == 0 then
        table.insert(rows, ui.column({ padding = 16, gap = 8 }, {
            ui.label({
                text = status ~= "" and status or "No chats yet",
                color = "on_surface_variant",
            }),
            ui.label({
                text = "Ctrl+R to refresh",
                fontSize = 11,
                color = "on_surface_variant",
            }),
        }))
    else
        for i, chat in ipairs(chats) do
            local isSelected = i == selected
            table.insert(rows, ui.row({
                key = "chat-" .. i,
                paddingH = 10,
                paddingV = 8,
                gap = 8,
                radius = 8,
                align = "center",
                fill = isSelected and "primary_container" or nil,
                onClick = function()
                    selected = i
                    openSelected()
                end,
            }, {
                ui.column({ flexGrow = 1, gap = 2 }, {
                    ui.label({
                        text = chatName(chat),
                        fontWeight = isSelected and "bold" or "normal",
                        maxLines = 1,
                    }),
                    ui.label({
                        text = preview(chat),
                        fontSize = 11,
                        color = "on_surface_variant",
                        maxLines = 1,
                    }),
                }),
                ui.label({
                    text = timeLabel(chat.last_ts),
                    fontSize = 10,
                    color = "on_surface_variant",
                }),
            }))
        end
    end

    panel.render(ui.column({ flexGrow = 1 }, {
        header,
        divider,
        ui.scroll({
            flexGrow = 1,
            paddingH = 8,
            paddingV = 6,
            revealKey = "chat-" .. selected,
        }, rows),
        footer,
    }))
end

function fetchChats()
    if refreshing then
        return
    end
    refreshing = true
    local accepted = noctalia.http({
        url = BASE .. "/chats",
        method = "GET",
        headers = { "Accept: application/json" },
    }, function(res)
        refreshing = false
        if not open then
            return
        end
        if not res.ok or res.status ~= 200 then
            if not busy then
                status = "daemon unreachable (HTTP " .. tostring(res.status or 0) .. ")"
            end
            render()
            return
        end
        local decoded, err = noctalia.json.decode(res.body or "")
        if type(decoded) ~= "table" then
            if not busy then
                status = "bad response: " .. tostring(err or "invalid JSON")
            end
            render()
            return
        end
        local current = chats[selected]
        local selectedJid = current and current.jid or nil
        chats = decoded
        if not busy then
            status = ""
        end
        if view == "thread" then
            local idx, chat = findChat(activeJid)
            if idx and chat then
                selected = idx
                local count = #(chat.messages or {})
                if threadStickBottom then
                    selectedMsg = math.max(1, count)
                else
                    selectedMsg = math.clamp(selectedMsg, 1, math.max(1, count))
                end
                local lastId = lastMessageId(chat)
                if lastId ~= lastThreadMsgId then
                    lastThreadMsgId = lastId
                    if threadStickBottom then
                        scrollRev = scrollRev + 1
                    end
                end
            else
                view = "list"
                activeJid = nil
                lastThreadMsgId = nil
            end
        else
            local idx = findChat(selectedJid)
            if idx then
                selected = idx
            else
                selected = clampIndex(selected)
            end
        end
        render()
    end)
    if not accepted then
        refreshing = false
        if not busy then
            status = "HTTP request failed"
        end
        render()
    end
end

function sendMessage(text)
    local body = noctalia.string.trim(tostring(text or ""))
    if body == "" or not activeJid or busy then
        return
    end
    busy = true
    status = "sending…"
    render()

    local payload = noctalia.json.encode({ jid = activeJid, text = body })
    local accepted = noctalia.http({
        url = BASE .. "/send",
        method = "POST",
        body = payload,
        headers = { "Content-Type: application/json", "Accept: application/json" },
    }, function(res)
        busy = false
        if not open then
            return
        end
        if not res.ok or res.status ~= 200 then
            local reason = "HTTP " .. tostring(res.status or 0)
            local parsed = noctalia.json.decode(res.body or "")
            if type(parsed) == "table" and parsed.error then
                reason = reason .. ": " .. tostring(parsed.error)
            end
            status = "send failed — " .. reason
            render()
            return
        end
        draft = ""
        composerGen = composerGen + 1
        status = ""
        fetchChats()
    end)
    if not accepted then
        busy = false
        status = "HTTP request failed"
        render()
    end
end

function openSelected()
    local chat = chats[selected]
    if not chat then
        return
    end
    activeJid = chat.jid
    view = "thread"
    draft = ""
    composerGen = composerGen + 1
    lastThreadMsgId = lastMessageId(chat)
    selectedMsg = math.max(1, #(chat.messages or {}))
    threadStickBottom = true
    scrollRev = scrollRev + 1
    status = ""
    render()
end

function backToList()
    local previous = activeJid
    view = "list"
    activeJid = nil
    lastThreadMsgId = nil
    threadStickBottom = true
    draft = ""
    status = ""
    local idx = findChat(previous)
    if idx then
        selected = idx
    end
    render()
end

function onRefresh()
    fetchChats()
end

function onKey(chord, pressed)
    if not pressedTrue(pressed) then
        return
    end
    if chord == "ctrl+r" then
        fetchChats()
        return
    end
    if view == "list" then
        if chord == "up" or chord == "k" then
            if #chats > 0 then
                selected = ((selected - 2) % #chats) + 1
                render()
            end
        elseif chord == "down" or chord == "j" then
            if #chats > 0 then
                selected = (selected % #chats) + 1
                render()
            end
        elseif chord == "return" or chord == "l" then
            openSelected()
        end
    elseif view == "thread" then
        if chord == "ctrl+h" then
            backToList()
        elseif chord == "return" then
            sendMessage(draft)
        elseif chord == "ctrl+k" or chord == "ctrl+j" then
            local _, chat = findChat(activeJid)
            local count = #(chat and chat.messages or {})
            if count > 0 then
                local nextIndex = selectedMsg
                if chord == "ctrl+k" then
                    nextIndex = math.max(1, selectedMsg - 1)
                else
                    nextIndex = math.min(count, selectedMsg + 1)
                end
                if nextIndex ~= selectedMsg or threadStickBottom ~= (nextIndex == count) then
                    selectedMsg = nextIndex
                    threadStickBottom = nextIndex == count
                    render()
                end
            end
        end
    end
end

function update()
    if open then
        fetchChats()
    end
end

function onOpen(context)
    open = true
    view = "list"
    activeJid = nil
    lastThreadMsgId = nil
    draft = ""
    status = ""
    selected = clampIndex(selected)
    panel.setWantsSecondTicks(true)
    fetchChats()
end

function onClose()
    open = false
    busy = false
end

function onExit()
    open = false
end
