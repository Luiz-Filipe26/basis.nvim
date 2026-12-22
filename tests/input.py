"""Exercise real input and resize events in an attached headless Neovim UI."""

import os
import time
from pathlib import Path

import pynvim


def wait_for(nvim, expression):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        result = nvim.exec_lua(expression)
        if result:
            return result
        time.sleep(0.02)
    raise AssertionError((expression, nvim.command_output("messages")))


def main():
    nvim = pynvim.attach(
        "child",
        argv=[os.environ.get("NVIM", "nvim"), "--embed", "--headless", "-u", "NONE", "-i", "NONE", "-n"],
    )
    try:
        nvim.ui_attach(100, 35, rgb=True)
        nvim.exec_lua(
            """
            vim.opt.rtp:prepend(...)
            Basis = require("basis.nvim")
            Buffer = vim.api.nvim_get_current_buf()
            Window = vim.api.nvim_get_current_win()
            Basis.initialize_editable_buffer(Buffer, "aéx")
            assert(Basis.start_insert_at({window=Window, row=1, column=3}))
            vim.keymap.set("i", "<F5>", function()
                assert(Basis.enter_normal_mode(Window, function()
                    ContinuedIn = vim.api.nvim_get_mode().mode
                    Basis.start_insert_at_buffer_end(Window)
                end))
            end)
            vim.keymap.set("i", "<F6>", function()
                assert(Basis.enter_normal_mode(Window, function()
                    FinishedIn = vim.api.nvim_get_mode().mode
                end))
            end)
            """,
            str(Path.cwd()),
        )
        wait_for(nvim, "return Basis.is_editing_line(Window, 1)")
        nvim.input("!")
        wait_for(nvim, 'return Basis.get_buffer_text(Buffer) == "aé!x"')
        nvim.input("<F5>")
        wait_for(nvim, 'return ContinuedIn == "n" and Basis.is_editing_line(Window, 1)')
        nvim.input("?")
        wait_for(nvim, 'return Basis.get_buffer_text(Buffer) == "aé!x?"')
        nvim.input("<F6>")
        wait_for(nvim, 'return FinishedIn == "n" and vim.api.nvim_get_mode().mode == "n"')
        nvim.exec_lua(
            """
            local config = Basis.fit_anchored_float(Basis.get_cursor_position(Window), {
                width = 20, height = 4, placement_order = {"below"},
            })
            assert(config and config.width == 20 and config.height == 4)
            FirstBuffer = Basis.create_display_buffer()
            SecondBuffer = Basis.create_display_buffer()
            First = Basis.open_window(FirstBuffer, false, config, {title = "One", wrap = false})
            assert(not config.title and not vim.wo[First].wrap)
            Second = Basis.open_window(SecondBuffer, false, config)
            FirstEvents = 0
            SecondEvents = 0
            assert(Basis.observe_resize_until_buffer_wipeout(FirstBuffer, {scope="window", window_id=First}, function()
                FirstEvents = FirstEvents + 1
            end))
            assert(Basis.observe_resize_until_buffer_wipeout(SecondBuffer, {scope="window", window_id=Second}, function()
                SecondEvents = SecondEvents + 1
            end))
            """
        )
        nvim.command("redraw!")
        nvim.exec_lua("FirstEvents = 0; SecondEvents = 0; vim.api.nvim_win_set_width(First, 25)")
        nvim.command("redraw!")
        wait_for(nvim, "return FirstEvents == 1 and SecondEvents == 0")
        nvim.exec_lua("Basis.close_window_and_discard_buffer(First, FirstBuffer); vim.api.nvim_win_set_width(Second, 25)")
        nvim.command("redraw!")
        wait_for(nvim, "return FirstEvents == 1 and SecondEvents == 1")
        nvim.exec_lua(
            """
            assert(Basis.close_window_and_discard_buffer(Second, SecondBuffer))
            vim.cmd.startinsert()
            local continued = false
            assert(Basis.enter_normal_mode(Window, function() continued = true end))
            assert(continued)
            """
        )
        nvim.input("v")
        wait_for(nvim, 'return vim.api.nvim_get_mode().mode == "v"')
        nvim.exec_lua(
            """
            assert(Basis.enter_normal_mode(Window, function()
                VisualContinued = vim.api.nvim_get_mode().mode
            end))
            """
        )
        wait_for(nvim, 'return VisualContinued == "n"')
        nvim.exec_lua(
            """
            local lines = {"a漢b", "", string.rep("x", 200)}
            for row = 4, 60 do lines[row] = "line" end
            Basis.replace_buffer_lines(Buffer, lines)
            vim.wo[Window].wrap = false
            vim.api.nvim_win_set_cursor(Window, {1, 0})
            vim.cmd.redraw()
            local size = {width=20, height=4}
            local function fit(row, column, options)
                return Basis.fit_anchored_float({window=Window, row=row, column=column}, options or size)
            end
            local function expect_absence(config, issue)
                assert(config == nil and issue == nil, issue)
            end
            assert(fit(1, #"a漢b"))
            assert(fit(2, 0))
            expect_absence(fit(60, 0))
            expect_absence(fit(3, 199))
            expect_absence(fit(1, 0, {width=20, height=4, placement_order={"above"}}))
            vim.wo[Window].foldmethod = "manual"
            vim.cmd("2,3fold")
            vim.cmd.redraw()
            assert(fit(2, 0))
            expect_absence(fit(3, 0))
            vim.cmd.tabnew()
            expect_absence(fit(1, 0))
            """
        )
        print("PASS real mode transitions, resize events, and anchored float visibility")
    finally:
        nvim.command("qa!", async_=True)
        nvim.close()


if __name__ == "__main__":
    main()
