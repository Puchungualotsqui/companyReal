package main

import rl "vendor:raylib"
import "core:math"

INPUT_NAV_REPEAT_DELAY :: f32(0.35)
INPUT_NAV_REPEAT_RATE :: f32(0.11)
INPUT_NAV_STICK_THRESHOLD :: f32(0.35)
INPUT_CURSOR_BASE_SPEED :: f32(900)
INPUT_GAMEPAD_ZOOM_RATE :: f32(6)
INPUT_TRIGGER_THRESHOLD :: f32(0.35)
INPUT_GAMEPAD_COUNT :: 4

InputNavState :: struct {
	held:   bool,
	nextAt: f32,
}

InputState :: struct {
	options:              Options,
	gamepad:              i32, // -1 when none
	usingGamepad:         bool,
	cursorActive:         bool,
	cursorX, cursorY:     f32,
	cursorDelta:          rl.Vector2,
	mouseDelta:           rl.Vector2,
	wheel:                f32,
	cursorInitialized:    bool,
	cursorHidden:         bool,
	suppressGamepadClick: bool,
	confirmPressed:       bool,
	backPressed:          bool,
	leftPressed:          bool,
	leftDown:             bool,
	rightPressed:         bool,
	rightDown:            bool,
	navPressed:           [4]bool,
	nav:                  [4]InputNavState,
	leftX, leftY:         f32,
	rightX, rightY:       f32,
	dpadX, dpadY:         f32,
}

@(private = "file")
inputState: InputState

InputInit :: proc() {
	inputState = {}
	inputState.gamepad = -1
	rl.ShowCursor()
}

InputDeinit :: proc() {
	InputSetCursorHidden(false)
	inputState = {}
	inputState.gamepad = -1
}

InputSetCursorHidden :: proc(hidden: bool) {
	if hidden == inputState.cursorHidden do return
	inputState.cursorHidden = hidden
	if hidden {
		rl.HideCursor()
	} else {
		rl.ShowCursor()
	}
}

InputStickVector :: proc(x, y, deadzone: f32) -> rl.Vector2 {
	magnitude := math.sqrt(x*x+y*y)
	if magnitude <= deadzone do return {}
	normalized := clamp((magnitude-deadzone)/(1-deadzone), 0, 1)
	strength := math.sqrt(normalized)
	scale := strength/magnitude
	return rl.Vector2{x*scale, y*scale}
}

InputTriggerDown :: proc(gamepad: i32, button: rl.GamepadButton, axis: rl.GamepadAxis) -> bool {
	if rl.IsGamepadButtonDown(gamepad, button) do return true
	return rl.GetGamepadAxisMovement(gamepad, axis) > INPUT_TRIGGER_THRESHOLD
}

InputUpdate :: proc(options: Options, deltaTime: f32, menuInput: bool) {
	dt := clamp(deltaTime, 0, 0.1)
	inputState.options = options
	inputState.mouseDelta = rl.GetMouseDelta()
	inputState.wheel = rl.GetMouseWheelMove()
	inputState.cursorDelta = {}
	inputState.confirmPressed = false
	inputState.backPressed = false
	inputState.leftPressed = false
	inputState.leftDown = false
	inputState.rightPressed = false
	inputState.rightDown = false
	for index in 0..<len(inputState.navPressed) do inputState.navPressed[index] = false

	screenWidth := f32(rl.GetScreenWidth())
	screenHeight := f32(rl.GetScreenHeight())
	if !inputState.cursorInitialized && screenWidth > 0 && screenHeight > 0 {
		inputState.cursorX = screenWidth*0.5
		inputState.cursorY = screenHeight*0.5
		inputState.cursorInitialized = true
	}
	if screenWidth > 0 do inputState.cursorX = clamp(inputState.cursorX, 0, screenWidth-1)
	if screenHeight > 0 do inputState.cursorY = clamp(inputState.cursorY, 0, screenHeight-1)

	gamepad: i32 = -1
	if options.gamepadEnabled {
		for candidate in 0..<INPUT_GAMEPAD_COUNT {
			index := i32(candidate)
			if rl.IsGamepadAvailable(index) {
				gamepad = index
				break
			}
		}
	}
	if gamepad != inputState.gamepad {
		inputState.gamepad = gamepad
		inputState.nav = {}
		if gamepad < 0 {
			inputState.usingGamepad = false
			inputState.cursorActive = false
			inputState.suppressGamepadClick = false
			inputState.leftX = 0
			inputState.leftY = 0
			inputState.rightX = 0
			inputState.rightY = 0
			inputState.dpadX = 0
			inputState.dpadY = 0
		}
	}
	if gamepad < 0 {
		InputSetCursorHidden(false)
		return
	}

	leftX := rl.GetGamepadAxisMovement(gamepad, .LEFT_X)
	leftY := rl.GetGamepadAxisMovement(gamepad, .LEFT_Y)
	rightX := rl.GetGamepadAxisMovement(gamepad, .RIGHT_X)
	rightY := rl.GetGamepadAxisMovement(gamepad, .RIGHT_Y)
	inputState.leftX = leftX
	inputState.leftY = leftY
	inputState.rightX = rightX
	inputState.rightY = rightY

	deadzone := clamp(
		options.gamepadDeadzone,
		OPTIONS_DEADZONE_MIN,
		OPTIONS_DEADZONE_MAX,
	)
	leftVec := InputStickVector(leftX, leftY, deadzone)
	rightVec := InputStickVector(rightX, rightY, deadzone)

	aPressed := rl.IsGamepadButtonPressed(gamepad, .RIGHT_FACE_DOWN)
	aDown := rl.IsGamepadButtonDown(gamepad, .RIGHT_FACE_DOWN)
	bPressed := rl.IsGamepadButtonPressed(gamepad, .RIGHT_FACE_RIGHT)
	bDown := rl.IsGamepadButtonDown(gamepad, .RIGHT_FACE_RIGHT)
	startPressed := rl.IsGamepadButtonPressed(gamepad, .MIDDLE_RIGHT)
	startDown := rl.IsGamepadButtonDown(gamepad, .MIDDLE_RIGHT)
	xDown := rl.IsGamepadButtonDown(gamepad, .RIGHT_FACE_LEFT)
	yPressed := rl.IsGamepadButtonPressed(gamepad, .RIGHT_FACE_UP)
	yDown := rl.IsGamepadButtonDown(gamepad, .RIGHT_FACE_UP)
	selectDown := rl.IsGamepadButtonDown(gamepad, .MIDDLE_LEFT)
	leftBumper := rl.IsGamepadButtonDown(gamepad, .LEFT_TRIGGER_1)
	rightBumper := rl.IsGamepadButtonDown(gamepad, .RIGHT_TRIGGER_1)
	leftThumb := rl.IsGamepadButtonDown(gamepad, .LEFT_THUMB)
	rightThumb := rl.IsGamepadButtonDown(gamepad, .RIGHT_THUMB)
	upDown := rl.IsGamepadButtonDown(gamepad, .LEFT_FACE_UP)
	downDown := rl.IsGamepadButtonDown(gamepad, .LEFT_FACE_DOWN)
	leftPadDown := rl.IsGamepadButtonDown(gamepad, .LEFT_FACE_LEFT)
	rightPadDown := rl.IsGamepadButtonDown(gamepad, .LEFT_FACE_RIGHT)
	zoomIn := InputTriggerDown(gamepad, .RIGHT_TRIGGER_2, .RIGHT_TRIGGER)
	zoomOut := InputTriggerDown(gamepad, .LEFT_TRIGGER_2, .LEFT_TRIGGER)

	dpadX: f32 = (rightPadDown ? 1 : 0)-(leftPadDown ? 1 : 0)
	dpadY: f32 = (downDown ? 1 : 0)-(upDown ? 1 : 0)
	inputState.dpadX = dpadX
	inputState.dpadY = dpadY

	anyButton := aDown || bDown || xDown || yDown || startDown || selectDown ||
		leftBumper || rightBumper || leftThumb || rightThumb || upDown || downDown ||
		leftPadDown || rightPadDown || zoomIn || zoomOut
	gamepadActive := anyButton || leftVec.x != 0 || leftVec.y != 0 ||
		rightVec.x != 0 || rightVec.y != 0
	mouseActive := abs(inputState.mouseDelta.x) > 0.001 || abs(inputState.mouseDelta.y) > 0.001 ||
		rl.IsMouseButtonPressed(.LEFT) || rl.IsMouseButtonPressed(.RIGHT) ||
		rl.IsMouseButtonPressed(.MIDDLE) || rl.GetMouseWheelMove() != 0

	if mouseActive {
		inputState.usingGamepad = false
		inputState.suppressGamepadClick = false
	} else if gamepadActive {
		if !inputState.usingGamepad {
			inputState.usingGamepad = true
			inputState.suppressGamepadClick = true
		} else {
			inputState.suppressGamepadClick = false
		}
	} else {
		inputState.suppressGamepadClick = false
	}

	navThreshold := max(deadzone, INPUT_NAV_STICK_THRESHOLD)
	navRaw := [4]bool{
		upDown || leftY < -navThreshold,
		downDown || leftY > navThreshold,
		leftPadDown || leftX < -navThreshold,
		rightPadDown || leftX > navThreshold,
	}
	if inputState.usingGamepad {
		rightStickActive := rightVec.x != 0 || rightVec.y != 0
		focusNavActive := navRaw[0] || navRaw[1] || navRaw[2] || navRaw[3]
		if rightStickActive {
			inputState.cursorActive = true
		} else if focusNavActive {
			inputState.cursorActive = false
		}
		for index in 0..<4 {
			state := &inputState.nav[index]
			if navRaw[index] {
				if !state.held {
					state.held = true
					state.nextAt = INPUT_NAV_REPEAT_DELAY
					inputState.navPressed[index] = true
				} else {
					state.nextAt -= dt
					if state.nextAt <= 0 {
						state.nextAt = INPUT_NAV_REPEAT_RATE
						inputState.navPressed[index] = true
					}
				}
			} else {
				state.held = false
				state.nextAt = 0
			}
		}
	} else {
		inputState.nav = {}
	}

	if inputState.usingGamepad && screenWidth > 0 && screenHeight > 0 {
		speedScale := max(screenHeight/800, 0.5)
		cursorSpeed := INPUT_CURSOR_BASE_SPEED*speedScale*clamp(
			options.gamepadCursorSpeed,
			OPTIONS_CURSOR_SPEED_MIN,
			OPTIONS_CURSOR_SPEED_MAX,
		)
		oldX := inputState.cursorX
		oldY := inputState.cursorY
		newX := clamp(oldX+rightVec.x*cursorSpeed*dt, 0, screenWidth-1)
		newY := clamp(oldY+rightVec.y*cursorSpeed*dt, 0, screenHeight-1)
		inputState.cursorX = newX
		inputState.cursorY = newY
		inputState.cursorDelta = rl.Vector2{newX-oldX, newY-oldY}

		zoom := f32(0)
		if zoomIn do zoom += 1
		if zoomOut do zoom -= 1
		if zoom != 0 do inputState.wheel += zoom*INPUT_GAMEPAD_ZOOM_RATE*dt
	}

	if inputState.usingGamepad && !inputState.suppressGamepadClick {
		if !menuInput {
			inputState.leftPressed = aPressed
			inputState.leftDown = aDown
			inputState.rightPressed = yPressed
			inputState.rightDown = yDown
		} else if inputState.cursorActive {
			inputState.leftPressed = aPressed
			inputState.leftDown = aDown
		}
	}
	inputState.confirmPressed = inputState.usingGamepad && menuInput && !inputState.cursorActive && aPressed
	inputState.backPressed = inputState.usingGamepad && (bPressed || startPressed)
	InputSetCursorHidden(inputState.usingGamepad)
}

InputUsingGamepad :: proc() -> bool {
	return inputState.usingGamepad && inputState.gamepad >= 0
}

InputMousePosition :: proc() -> rl.Vector2 {
	if inputState.usingGamepad {
		return rl.Vector2{inputState.cursorX, inputState.cursorY}
	}
	return rl.GetMousePosition()
}

InputMouseDelta :: proc() -> rl.Vector2 {
	if inputState.usingGamepad do return inputState.cursorDelta
	return inputState.mouseDelta
}

InputMouseWheel :: proc() -> f32 {
	return inputState.wheel
}

InputMousePressed :: proc(button: rl.MouseButton) -> bool {
	if inputState.usingGamepad {
		if button == .LEFT do return inputState.leftPressed
		if button == .RIGHT do return inputState.rightPressed
		return false
	}
	return rl.IsMouseButtonPressed(button)
}

InputMouseDown :: proc(button: rl.MouseButton) -> bool {
	if inputState.usingGamepad {
		if button == .LEFT do return inputState.leftDown
		if button == .RIGHT do return inputState.rightDown
		return false
	}
	return rl.IsMouseButtonDown(button)
}

InputKeyPressed :: proc(key: rl.KeyboardKey) -> bool {
	if rl.IsKeyPressed(key) do return true
	if !inputState.usingGamepad do return false
	if key == .UP do return inputState.navPressed[0]
	if key == .DOWN do return inputState.navPressed[1]
	if key == .LEFT do return inputState.navPressed[2]
	if key == .RIGHT do return inputState.navPressed[3]
	if key == .ENTER || key == .KP_ENTER || key == .SPACE do return inputState.confirmPressed
	if key == .ESCAPE || key == .BACKSPACE do return inputState.backPressed
	return false
}

InputKeyPressedRaw :: proc(key: rl.KeyboardKey) -> bool {
	return rl.IsKeyPressed(key)
}

InputKeyDown :: proc(key: rl.KeyboardKey) -> bool {
	return rl.IsKeyDown(key)
}

InputCameraPan :: proc() -> rl.Vector2 {
	pan := rl.Vector2{}
	if rl.IsKeyDown(.A) do pan.x -= 1
	if rl.IsKeyDown(.D) do pan.x += 1
	if rl.IsKeyDown(.W) do pan.y -= 1
	if rl.IsKeyDown(.S) do pan.y += 1
	if inputState.gamepad >= 0 && inputState.options.gamepadEnabled {
		cameraSpeed := clamp(
			inputState.options.gamepadCameraSpeed,
			OPTIONS_CAMERA_SPEED_MIN,
			OPTIONS_CAMERA_SPEED_MAX,
		)
		deadzone := clamp(
			inputState.options.gamepadDeadzone,
			OPTIONS_DEADZONE_MIN,
			OPTIONS_DEADZONE_MAX,
		)
		stick := InputStickVector(inputState.leftX, inputState.leftY, deadzone)
		pan.x += stick.x*cameraSpeed+inputState.dpadX*cameraSpeed
		pan.y += stick.y*cameraSpeed+inputState.dpadY*cameraSpeed
	}
	return pan
}

InputDrawCursor :: proc() {
	if !InputUsingGamepad() do return
	scale := clamp(f32(rl.GetScreenHeight())/800, 0.8, 2)
	center := rl.Vector2{inputState.cursorX, inputState.cursorY}
	arm := 10*scale
	thick := 3*scale
	shadow := rl.Color{0, 0, 0, 170}
	gold := rl.Color{255, 226, 150, 255}
	rl.DrawLineEx(
		rl.Vector2{center.x-arm, center.y},
		rl.Vector2{center.x+arm, center.y},
		thick,
		shadow,
	)
	rl.DrawLineEx(
		rl.Vector2{center.x, center.y-arm},
		rl.Vector2{center.x, center.y+arm},
		thick,
		shadow,
	)
	rl.DrawLineEx(
		rl.Vector2{center.x-arm, center.y},
		rl.Vector2{center.x+arm, center.y},
		thick*0.45,
		gold,
	)
	rl.DrawLineEx(
		rl.Vector2{center.x, center.y-arm},
		rl.Vector2{center.x, center.y+arm},
		thick*0.45,
		gold,
	)
	rl.DrawCircleV(center, 2.2*scale, gold)
}
