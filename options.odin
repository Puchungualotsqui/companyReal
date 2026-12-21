package main

import rl "vendor:raylib"
import "core:fmt"
import "core:os"
import "core:strconv"

Options :: struct {
	fullscreen:   bool,
	vsync:        bool,
	masterVolume: f32, // 0..1
	uiSounds:     bool,
	language:     [LANG_CODE_MAX]u8,
	languageLen:  int,
}

OPTIONS_PATH :: "options.cfg"
OPTIONS_VOLUME_STEP :: f32(0.1)

OptionsDefault :: proc() -> Options {
	return Options {
		fullscreen = false,
		vsync = true,
		masterVolume = 0.8,
		uiSounds = true,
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
		case "master_volume":
			if parsed, ok := strconv.parse_f32(value); ok {
				options.masterVolume = clamp(parsed, 0, 1)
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
	buffer: [256]u8
	text := fmt.bprintf(
		buffer[:],
		"fullscreen=%d\nvsync=%d\nmaster_volume=%.2f\nui_sounds=%d\nlanguage=%s\n",
		opts.fullscreen ? 1 : 0,
		opts.vsync ? 1 : 0,
		opts.masterVolume,
		opts.uiSounds ? 1 : 0,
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
