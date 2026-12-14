package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import http "../../odin-http"
import wsserver "../../wsServer"

SERVER_DEFAULT_PORT :: 8080
SERVER_DEFAULT_DB :: "companiaReal.db"

ServerOptions :: struct {
	port:   int,
	wsPort: int,
	dbPath: string,
}

relayState: RelayState

ServerOptionsParse :: proc() -> ServerOptions {
	options := ServerOptions {
		port   = SERVER_DEFAULT_PORT,
		wsPort = wsserver.RELAY_DEFAULT_PORT,
		dbPath = SERVER_DEFAULT_DB,
	}
	for index := 1; index < len(os.args); index += 1 {
		argument := os.args[index]
		if argument == "--port" && index+1 < len(os.args) {
			index += 1
			value, ok := strconv.parse_int(os.args[index], 10)
			if ok && value > 0 && value < 65536 do options.port = value
		} else if strings.has_prefix(argument, "--port=") {
			value, ok := strconv.parse_int(argument[len("--port="):], 10)
			if ok && value > 0 && value < 65536 do options.port = value
		} else if argument == "--ws-port" && index+1 < len(os.args) {
			index += 1
			value, ok := strconv.parse_int(os.args[index], 10)
			if ok && value > 0 && value < 65536 do options.wsPort = value
		} else if strings.has_prefix(argument, "--ws-port=") {
			value, ok := strconv.parse_int(argument[len("--ws-port="):], 10)
			if ok && value > 0 && value < 65536 do options.wsPort = value
		} else if argument == "--db" && index+1 < len(os.args) {
			index += 1
			options.dbPath = os.args[index]
		} else if strings.has_prefix(argument, "--db=") {
			options.dbPath = argument[len("--db="):]
		}
	}
	return options
}

main :: proc() {
	options := ServerOptionsParse()
	if !DbOpen(&serverState.db, options.dbPath) {
		fmt.eprintf("server: could not open database %s\n", options.dbPath)
		os.exit(1)
	}
	defer DbClose(&serverState.db)
	DbExpireOrphanedPlaying(&serverState.db)
	if !RelayInit(&relayState, options.wsPort) {
		fmt.eprintln("server: could not start relay listener")
		return
	}
	defer RelayDeinit(&relayState)

	server: http.Server
	http.server_shutdown_on_interrupt(&server)
	router: http.Router
	http.router_init(&router)
	defer http.router_destroy(&router)

	ApiSetupRoutes(&router)
	handler := http.router_handler(&router)
	fmt.printf(
		"compania-real server listening: rest=%d relay=%d (db %s)\n",
		options.port,
		options.wsPort,
		options.dbPath,
	)
	err := http.listen_and_serve(&server, handler, ApiEndpointFromPort(options.port))
	if err != nil {
		fmt.eprintf("server stopped with error: %v\n", err)
		return
	}
}
