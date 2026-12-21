package main

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"

@(private = "file")
langFiles := #load_directory("lang")
LANG_SUFFIX :: ".tsv"
LANG_CODE_MAX :: 16

LocPattern :: struct {
	source:      string,
	translation: cstring,
}

LocLanguage :: struct {
	code:     string,
	name:     string,
	entries:  map[string]cstring, // English source line -> localized line
	patterns: [dynamic]LocPattern, // entries with format specifiers
}

locState: struct {
	loaded:    bool,
	languages: [dynamic]LocLanguage,
	active:    int,
}

LocCStringLen :: proc(c: cstring) -> int {
	if c == nil do return 0
	ptr := cast([^]u8)c
	length := 0
	for ptr[length] != 0 do length += 1
	return length
}

LocCStringToStr :: proc(c: cstring) -> string {
	length := LocCStringLen(c)
	if length <= 0 do return ""
	return string((cast([^]u8)c)[:length])
}

LocTrimSpace :: proc(text: string) -> string {
	start := 0
	end := len(text)
	for start < end && (text[start] == ' ' || text[start] == '\t') do start += 1
	for end > start && (text[end-1] == ' ' || text[end-1] == '\t') do end -= 1
	return text[start:end]
}

LocHasFormat :: proc(text: string) -> bool {
	index := 0
	for index < len(text) {
		if text[index] != '%' {
			index += 1
			continue
		}
		if index+1 < len(text) && text[index+1] == '%' {
			index += 2
			continue
		}
		return true
	}
	return false
}

LocScanSpec :: proc(template: string, percentIndex: int) -> (next: int, conv: u8, ok: bool) {
	index := percentIndex+1
	if index >= len(template) do return percentIndex, 0, false
	if template[index] == '%' {
		return index+1, '%', true
	}
	for index < len(template) {
		ch := template[index]
		if ch == '+' || ch == '-' || ch == ' ' || ch == '#' || ch == '0' {
			index += 1
		} else {
			break
		}
	}
	for index < len(template) && template[index] >= '0' && template[index] <= '9' do index += 1
	if index < len(template) && template[index] == '.' {
		index += 1
		for index < len(template) && template[index] >= '0' && template[index] <= '9' do index += 1
	}
	if index >= len(template) do return percentIndex, 0, false
	return index+1, template[index], true
}

LocFindSubstring :: proc(text: string, start: int, needle: string) -> int {
	if len(needle) == 0 do return start
	limit := len(text)-len(needle)
	for index := start; index <= limit; index += 1 {
		matches := true
		for offset in 0..<len(needle) {
			if text[index+offset] != needle[offset] {
				matches = false
				break
			}
		}
		if matches do return index
	}
	return -1
}

LocMatchPattern :: proc(template, text: string, captures: ^[8]string) -> (count: int, ok: bool) {
	ti := 0
	ri := 0
	for ti < len(template) {
		if template[ti] != '%' {
			if ri >= len(text) || text[ri] != template[ti] do return 0, false
			ti += 1
			ri += 1
			continue
		}
		next, conv, specOk := LocScanSpec(template, ti)
		if !specOk do return 0, false
		if conv == '%' {
			if ri >= len(text) || text[ri] != '%' do return 0, false
			ri += 1
			ti = next
			continue
		}
		if count >= len(captures) do return 0, false
		startR := ri
		switch conv {
		case 's':
			litEnd := next
			for litEnd < len(template) && template[litEnd] != '%' do litEnd += 1
			if litEnd > next {
				literal := template[next:litEnd]
				found := LocFindSubstring(text, ri, literal)
				if found < 0 do return 0, false
				captures[count] = text[ri:found]
				count += 1
				ri = found
			} else if next >= len(template) {
				captures[count] = text[ri:]
				count += 1
				ri = len(text)
			} else {
				if ri >= len(text) do return 0, false
				captures[count] = text[ri:ri+1]
				count += 1
				ri += 1
			}
		case 'd':
			if ri < len(text) && (text[ri] == '+' || text[ri] == '-') do ri += 1
			digitStart := ri
			for ri < len(text) && text[ri] >= '0' && text[ri] <= '9' do ri += 1
			if ri == digitStart do return 0, false
			captures[count] = text[startR:ri]
			count += 1
		case 'f':
			if ri < len(text) && (text[ri] == '+' || text[ri] == '-') do ri += 1
			digitStart := ri
			for ri < len(text) && text[ri] >= '0' && text[ri] <= '9' do ri += 1
			if ri < len(text) && text[ri] == '.' {
				ri += 1
				for ri < len(text) && text[ri] >= '0' && text[ri] <= '9' do ri += 1
			}
			if ri == digitStart do return 0, false
			captures[count] = text[startR:ri]
			count += 1
		case 'x', 'X':
			digitStart := ri
			for ri < len(text) {
				ch := text[ri]
				isHex := (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') ||
					(ch >= 'A' && ch <= 'F')
				if !isHex do break
				ri += 1
			}
			if ri == digitStart do return 0, false
			captures[count] = text[startR:ri]
			count += 1
		case:
			return 0, false
		}
		ti = next
	}
	if ri != len(text) do return 0, false
	return count, true
}

LocLocalizeCapture :: proc(value: string) -> string {
	if !locState.loaded || locState.active < 0 || locState.active >= len(locState.languages) {
		return value
	}
	language := &locState.languages[locState.active]
	if translated, ok := language.entries[value]; ok {
		return LocCStringToStr(translated)
	}
	return value
}

LocRenderPattern :: proc(translation: cstring, captures: []string) -> cstring {
	text := LocCStringToStr(translation)
	@(static) buffers: [8][1024]u8
	@(static) nextBuffer: int
	buffer := &buffers[nextBuffer%len(buffers)]
	nextBuffer = (nextBuffer+1)%len(buffers)
	out := 0
	ti := 0
	capIndex := 0
	for ti < len(text) {
		ch := text[ti]
		if ch != '%' {
			if out+1 < len(buffer) {
				buffer[out] = ch
				out += 1
			}
			ti += 1
			continue
		}
		next, conv, specOk := LocScanSpec(text, ti)
		if !specOk {
			if out+1 < len(buffer) {
				buffer[out] = '%'
				out += 1
			}
			ti += 1
			continue
		}
		if conv == '%' {
			if out+1 < len(buffer) {
				buffer[out] = '%'
				out += 1
			}
			ti = next
			continue
		}
		if capIndex < len(captures) {
			value := LocLocalizeCapture(captures[capIndex])
			capIndex += 1
			for index in 0..<len(value) {
				if out+1 >= len(buffer) do break
				buffer[out] = value[index]
				out += 1
			}
		}
		ti = next
	}
	buffer[out] = 0
	return cstring(&buffer[0])
}

LocCompilePatterns :: proc(language: ^LocLanguage) {
	for key, value in language.entries {
		if LocHasFormat(key) {
			append(&language.patterns, LocPattern{source = key, translation = value})
		}
	}
}

LocLoadData :: proc(data: []byte, fallbackCode: string) -> (language: LocLanguage, ok: bool) {
	if len(data) == 0 do return {}, false
	text := string(data)
	if len(text) >= 3 && text[0] == 0xEF && text[1] == 0xBB && text[2] == 0xBF {
		text = text[3:]
	}
	language.code = strings.clone(fallbackCode)
	language.name = strings.clone(fallbackCode)
	language.entries = make(map[string]cstring)
	language.patterns = make([dynamic]LocPattern, 0, 16)

	index := 0
	for index < len(text) {
		lineEnd := index
		for lineEnd < len(text) && text[lineEnd] != '\n' do lineEnd += 1
		line := text[index:lineEnd]
		if len(line) > 0 && line[len(line)-1] == '\r' do line = line[:len(line)-1]
		index = lineEnd+1
		if len(line) == 0 do continue
		if line[0] == '#' {
			if strings.has_prefix(line, "#name") {
				eq := -1
				for i in 0..<len(line) {
					if line[i] == '=' {
						eq = i
						break
					}
				}
				if eq >= 0 {
					name := LocTrimSpace(line[eq+1:])
					if len(name) > 0 {
						delete(language.name)
						language.name = strings.clone(name)
					}
				}
			}
			continue
		}
		tab := -1
		for i in 0..<len(line) {
			if line[i] == '\t' {
				tab = i
				break
			}
		}
		if tab <= 0 do continue
		source := line[:tab]
		translation := line[tab+1:]
		if len(translation) == 0 do continue
		key := strings.clone(source)
		if old, exists := language.entries[key]; exists {
			delete(key)
			delete(old)
		}
		language.entries[key] = strings.clone_to_cstring(translation, context.allocator)
	}
	LocCompilePatterns(&language)
	return language, true
}

LocAddBuiltinEnglish :: proc() {
	language := LocLanguage{
		code     = strings.clone("en"),
		name     = strings.clone("English"),
		entries  = make(map[string]cstring),
		patterns = make([dynamic]LocPattern, 0, 4),
	}
	append(&locState.languages, language)
}

LocShutdown :: proc() {
	for &language in locState.languages {
		delete(language.patterns)
		for key, value in language.entries {
			delete(key)
			delete(value)
		}
		delete(language.entries)
		delete(language.code)
		delete(language.name)
	}
	delete(locState.languages)
	locState.languages = nil
	locState.active = -1
	locState.loaded = false
}

LocInit :: proc(preferredCode: string) {
	LocShutdown()
	locState.active = -1
	files: [dynamic]runtime.Load_Directory_File
	defer delete(files)
	for entry in langFiles {
		if !strings.has_suffix(entry.name, LANG_SUFFIX) do continue
		append(&files, entry)
	}
	slice.sort_by(files[:], proc(a, b: runtime.Load_Directory_File) -> bool {
		return a.name < b.name
	})

	loadedEnglish := false
	for entry in files {
		code := entry.name[:len(entry.name)-len(LANG_SUFFIX)]
		if code != "en" do continue
		if language, ok := LocLoadData(entry.data, "en"); ok {
			append(&locState.languages, language)
			loadedEnglish = true
		}
		break
	}
	if !loadedEnglish {
		LocAddBuiltinEnglish()
	}
	for entry in files {
		code := entry.name[:len(entry.name)-len(LANG_SUFFIX)]
		if code == "en" do continue
		if language, ok := LocLoadData(entry.data, code); ok {
			append(&locState.languages, language)
		}
	}
	locState.active = LocFind(preferredCode)
	if locState.active < 0 do locState.active = LocFind("en")
	if locState.active < 0 && len(locState.languages) > 0 do locState.active = 0
	locState.loaded = true
}

LocFind :: proc(code: string) -> int {
	for language, index in locState.languages {
		if language.code == code do return index
	}
	return -1
}

LocCount :: proc() -> int {
	return len(locState.languages)
}

LocCodeAt :: proc(index: int) -> string {
	if index < 0 || index >= len(locState.languages) do return "en"
	return locState.languages[index].code
}

LocNameAt :: proc(index: int) -> string {
	if index < 0 || index >= len(locState.languages) do return "English"
	return locState.languages[index].name
}

LocActiveCode :: proc() -> string {
	if locState.active < 0 || locState.active >= len(locState.languages) do return "en"
	return locState.languages[locState.active].code
}

LocActiveName :: proc() -> string {
	if locState.active < 0 || locState.active >= len(locState.languages) do return "English"
	return locState.languages[locState.active].name
}

LocSetActiveCode :: proc(code: string) -> bool {
	index := LocFind(code)
	if index < 0 do return false
	locState.active = index
	return true
}

LocString :: proc(text: string) -> string {
	if !locState.loaded || locState.active < 0 || locState.active >= len(locState.languages) {
		return text
	}
	language := &locState.languages[locState.active]
	if translated, ok := language.entries[text]; ok {
		return LocCStringToStr(translated)
	}
	for pattern in language.patterns {
		captures: [8]string
		count, ok := LocMatchPattern(pattern.source, text, &captures)
		if ok && count > 0 {
			return LocCStringToStr(LocRenderPattern(pattern.translation, captures[:count]))
		}
	}
	return text
}

Loc :: proc(text: cstring) -> cstring {
	if text == nil || !locState.loaded || locState.active < 0 ||
		locState.active >= len(locState.languages) {
		return text
	}
	language := &locState.languages[locState.active]
	key := LocCStringToStr(text)
	if translated, ok := language.entries[key]; ok {
		return translated
	}
	for pattern in language.patterns {
		captures: [8]string
		count, ok := LocMatchPattern(pattern.source, key, &captures)
		if ok && count > 0 {
			return LocRenderPattern(pattern.translation, captures[:count])
		}
	}
	return text
}

LocFmt :: proc(format: cstring, args: ..any) -> cstring {
	translated := Loc(format)
	return fmt.ctprintf(LocCStringToStr(translated), ..args)
}
