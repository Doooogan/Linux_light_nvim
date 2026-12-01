-- =====================================================================
-- Auto-sync the zettelkasten from nvim, using the same ~/bin/zk-sync the
-- boot/shutdown services run. Everything is in the background: nvim never
-- waits on the network.
--
--   on open      sync (pull what other devices did), then reload buffers
--                and refresh the agenda if it's open
--   after saves  in the vault, debounced: one sync DEBOUNCE_MS after the
--                last :w, so frequent saves don't each push
--   on quit      sync detached, so nvim exits immediately and the push
--                finishes on its own
--
-- zk-sync holds a lock, so overlapping runs (a save-sync still going when you
-- quit, the boot service at login) wait their turn instead of colliding.
--
-- Turns itself off when zk-sync isn't installed (e.g. nvim inside proot on
-- the phone, where the Termux widget scripts do the syncing), or when
-- ZK_NO_AUTOSYNC is set in the environment.
--
--   :ZkSync      sync now
--   :ZkSyncLog   open the sync log
-- =====================================================================

local S = {}

local vault = vim.g.zettel_vault or vim.fn.expand("~/zettelkasten/")
local script = vim.g.zk_sync_script or vim.fn.expand("~/bin/zk-sync")
local log_file = vim.fn.expand("~/.local/state/zk-sync.log")
local DEBOUNCE_MS = vim.g.zk_sync_debounce_ms or 45 * 1000

local ERRORS = {
    [1] = "vault repo missing",
    [2] = "commit failed",
    [3] = "pull failed (rebase aborted, your commits are safe)",
    [4] = "push failed",
    [5] = "another sync was still running",
}

local function enabled()
    return vim.env.ZK_NO_AUTOSYNC == nil and vim.fn.executable(script) == 1
end

local running = false
local again = false  -- a sync was requested while one was running

-- After a pull: reload unmodified buffers that changed on disk, and redraw
-- the agenda if it's open (re-render also runs refill / recurring spawn).
local function after_pull()
    vim.o.autoread = true
    pcall(vim.cmd, "silent! checktime")
    local agenda = vim.fn.bufnr("[Agenda]")
    if agenda ~= -1 and vim.fn.bufwinid(agenda) ~= -1 then
        local ok, pm = pcall(require, "config.tk_functions.zettel_pm")
        if ok and pm.refresh_agenda then pcall(pm.refresh_agenda) end
    end
end

function S.sync(reason, opts)
    opts = opts or {}
    if not enabled() then return end
    if running and not opts.detach then
        again = true
        return
    end
    local env = { ZK_SYNC_REASON = "(nvim " .. reason .. ")" }
    if opts.detach then
        -- nvim is exiting: hand the job off and don't wait for it.
        vim.fn.jobstart({ script }, { detach = true, env = env })
        return
    end
    running = true
    vim.fn.jobstart({ script }, {
        env = env,
        on_exit = function(_, code)
            vim.schedule(function()
                running = false
                if code == 0 then
                    after_pull()
                    if opts.verbose then
                        vim.notify("zk-sync: done", vim.log.levels.INFO)
                    end
                else
                    vim.notify("zk-sync: " .. (ERRORS[code] or ("exit " .. code))
                        .. " — :ZkSyncLog for details", vim.log.levels.WARN)
                end
                if again then
                    again = false
                    S.sync("queued")
                end
            end)
        end,
    })
end

-- Debounced save-sync: each write in the vault restarts the timer.
local timer = nil
local function schedule_sync()
    if not enabled() then return end
    if timer then timer:stop() else timer = vim.uv.new_timer() end
    timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(function() S.sync("save") end))
end

local group = vim.api.nvim_create_augroup("ZkAutoSync", { clear = true })

vim.api.nvim_create_autocmd("VimEnter", {
    group = group,
    callback = function() S.sync("open") end,
})

vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    pattern = vault .. "*",
    callback = schedule_sync,
})

vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
        if timer then timer:stop() end
        -- Detached: nvim exits now; the commit/push finishes on its own.
        S.sync("quit", { detach = true })
    end,
})

vim.api.nvim_create_user_command("ZkSync", function()
    S.sync("manual", { verbose = true })
end, {})
vim.api.nvim_create_user_command("ZkSyncLog", function()
    vim.cmd("edit " .. vim.fn.fnameescape(log_file))
    vim.cmd("normal! G")
end, {})

return S
