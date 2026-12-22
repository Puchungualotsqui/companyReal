package main

import rl "vendor:raylib"
import "core:fmt"
import "core:os"
import "core:strconv"

Options :: struct {
	fullscreen:         bool,
	vsync:              bool,
	masterVolume:       f32, // 0..1
	uiSounds:           bool,
	gamepadEnabled:     bool,
	gamepadCursorSpeed: f32, // 0.4..2.0 multiplier
	gamepadCameraSpeed: f32, // 0.4..2.0 multiplier
	gamepadDeadzone:    f32, // 0.05..0.6
	hintsEnabled:       bool, // Show contextual hints during early play
	language:           [LANG_CODE_MAX]u8,
	languageLen:        int,
}

OPTIONS_PATH :: "options.cfg"
OPTIONS_VOLUME_STEP :: f32(0.1)
OPTIONS_CURSOR_SPEED_MIN :: f32(0.4)
OPTIONS_CURSOR_SPEED_MAX :: f32(2.0)
OPTIONS_CAMERA_SPEED_MIN :: f32(0.4)
OPTIONS_CAMERA_SPEED_MAX :: f32(2.0)
OPTIONS_DEADZONE_MIN :: f32(0.05)
OPTIONS_DEADZONE_MAX :: f32(0.6)
OPTIONS_SPEED_STEP :: f32(0.1)
OPTIONS_DEADZONE_STEP :: f32(0.05)

OptionsDefault :: proc() -> Options {
	return Options {
		fullscreen = false,
		vsync = true,
		masterVolume = 0.8,
		uiSounds = true,
		gamepadEnabled = true,
		gamepadCursorSpeed = 1,
		gamepadCameraSpeed = 1,
		gamepadDeadzone = 0.25,
		hintsEnabled = true,
	}
}

OptionsLanguageCode :: proc(options: ^Options) -> string {
	return string(options.language[:options.languageLen])
}

OptionsSetLanguage :: proc(options: ^Options, code: string) {
	length := clamp(len(code), 0, len(options.language))
	options.language = {}
	if length > 0 do copy(options.language[:length], code[:length])
	options.languageLen = length
}

OptionsParse :: proc(text: string) -> Options {
	options := OptionsDefault()
	remaining := text
	for len(remaining) > 0 {
		lineEnd := len(remaining)
		for index in 0..<len(remaining) {
			if remaining[index] == '\n' {
				lineEnd = index
				break
			}
		}
		line := remaining[:lineEnd]
		if lineEnd < len(remaining) {
			remaining = remaining[lineEnd+1:]
		} else {
			remaining = remaining[lineEnd:]
		}
		if len(line) > 0 && line[len(line)-1] == '\r' do line = line[:len(line)-1]
		separator := -1
		for index in 0..<len(line) {
			if line[index] == '=' {
				separator = index
				break
			}
		}
		if separator < 0 do continue
		key := line[:separator]
		value := line[separator+1:]
		switch key {
		case "fullscreen":
			options.fullscreen = value == "1"
		case "vsync":
			options.vsync = value == "1"
		case "ui_sounds":
			options.uiSounds = value == "1"
		case "hints":
			options.hintsEnabled = value == "1"
		case "master_volume":
			if parsed, ok := strconv.parse_f32(value); ok {
				options.masterVolume = clamp(parsed, 0, 1)
			}
		case "gamepad":
			options.gamepadEnabled = value == "1"
		case "gamepad_cursor_speed":
			if parsed, ok := strconv.parse_f32(value); ok {
				options.gamepadCursorSpeed = clamp(
					parsed,
					OPTIONS_CURSOR_SPEED_MIN,
					OPTIONS_CURSOR_SPEED_MAX,
				)
			}
		case "gamepad_camera_speed":
			if parsed, ok := strconv.parse_f32(value); ok {
				options.gamepadCameraSpeed = clamp(
					parsed,
					OPTIONS_CAMERA_SPEED_MIN,
					OPTIONS_CAMERA_SPEED_MAX,
				)
			}
		case "gamepad_deadzone":
			if parsed, ok := strconv.parse_f32(value); ok {
				options.gamepadDeadzone = clamp(
					parsed,
					OPTIONS_DEADZONE_MIN,
					OPTIONS_DEADZONE_MAX,
				)
			}
		case "language":
			length := clamp(len(value), 0, LANG_CODE_MAX)
			options.language = {}
			if length > 0 do copy(options.language[:length], value[:length])
			options.languageLen = length
		}
	}
	return options
}

OptionsLoad :: proc() -> Options {
	data, err := os.read_entire_file(OPTIONS_PATH, context.allocator)
	if err != nil do return OptionsDefault()
	defer delete(data)
	return OptionsParse(string(data))
}

OptionsSave :: proc(options: Options) {
	opts := options
	buffer: [384]u8
	text := fmt.bprintf(
		buffer[:],
		"fullscreen=%d\nvsync=%d\nmaster_volume=%.2f\nui_sounds=%d\nhints=%d\ngamepad=%d\ngamepad_cursor_speed=%.2f\ngamepad_camera_speed=%.2f\ngamepad_deadzone=%.2f\nlanguage=%s\n",
		opts.fullscreen ? 1 : 0,
		opts.vsync ? 1 : 0,
		opts.masterVolume,
		opts.uiSounds ? 1 : 0,
		opts.hintsEnabled ? 1 : 0,
		opts.gamepadEnabled ? 1 : 0,
		opts.gamepadCursorSpeed,
		opts.gamepadCameraSpeed,
		opts.gamepadDeadzone,
		OptionsLanguageCode(&opts),
	)
	_ = os.write_entire_file(OPTIONS_PATH, text)
}

OptionsApplyGraphics :: proc(options: Options) {
	if rl.IsWindowFullscreen() != options.fullscreen do rl.ToggleFullscreen()
	if options.vsync {
		rl.SetWindowState({.VSYNC_HINT})
	} else {
		rl.ClearWindowState({.VSYNC_HINT})
	}
}
