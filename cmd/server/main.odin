package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import http "../../odin-http"
import wsserver "../../wsServer"

SERVER_DEFAULT_PORT :: 8080
SERVER_DEFAULT_DB :: "companiaReal.db"

ServerOptions :: struct {
	port:                int,
	wsPort:              int,
	dbPath:              string,
	bindAddress:         string,
	maxConnectionsPerIP: int,
	ipBackoffSeconds:    int,
}

ServerBindAddress :: proc(bindAddress: string) -> (net.IP4_Address, bool) {
	if len(bindAddress) == 0 || bindAddress == "0.0.0.0" || bindAddress == "*" {
		return net.IP4_Any, true
	}
	if bindAddress == "localhost" || bindAddress == "127.0.0.1" do return net.IP4_Loopback, true
	return net.parse_ip4_address(bindAddress)
}

relayState: RelayState

ServerOptionsParse :: proc() -> ServerOptions {
	options := ServerOptions {
		port                = SERVER_DEFAULT_PORT,
		wsPort              = wsserver.RELAY_DEFAULT_PORT,
		dbPath              = SERVER_DEFAULT_DB,
		maxConnectionsPerIP = RELAY_MAX_CONNECTIONS_PER_IP,
		ipBackoffSeconds    = RELAY_IP_BACKOFF_SECONDS,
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
		} else if argument == "--bind" && index+1 < len(os.args) {
			index += 1
			options.bindAddress = os.args[index]
		} else if strings.has_prefix(argument, "--bind=") {
			options.bindAddress = argument[len("--bind="):]
		} else if argument == "--behind-proxy" {
			options.bindAddress = "127.0.0.1"
		} else if argument == "--max-connections-per-ip" && index+1 < len(os.args) {
			index += 1
			value, ok := strconv.parse_int(os.args[index], 10)
			if ok && value >= 0 do options.maxConnectionsPerIP = value
		} else if strings.has_prefix(argument, "--max-connections-per-ip=") {
			value, ok := strconv.parse_int(argument[len("--max-connections-per-ip="):], 10)
			if ok && value >= 0 do options.maxConnectionsPerIP = value
		} else if argument == "--ip-backoff" && index+1 < len(os.args) {
			index += 1
			value, ok := strconv.parse_int(os.args[index], 10)
			if ok && value >= 0 do options.ipBackoffSeconds = value
		} else if strings.has_prefix(argument, "--ip-backoff=") {
			value, ok := strconv.parse_int(argument[len("--ip-backoff="):], 10)
			if ok && value >= 0 do options.ipBackoffSeconds = value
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
	bindAddress, bindOk := ServerBindAddress(options.bindAddress)
	if !bindOk {
		fmt.eprintf("server: invalid bind address %s\n", options.bindAddress)
		return
	}
	if !RelayInit(
		&relayState,
		bindAddress,
		options.wsPort,
		options.maxConnectionsPerIP,
		options.ipBackoffSeconds,
	) {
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
		"compania-real server listening: rest=%d relay=%d (db %s, max/ip=%d, ip-backoff=%ds)\n",
		options.port,
		options.wsPort,
		options.dbPath,
		options.maxConnectionsPerIP,
		options.ipBackoffSeconds,
	)
	err := http.listen_and_serve(&server, handler, ApiEndpointFromPort(options.port, bindAddress))
	if err != nil {
		fmt.eprintf("server stopped with error: %v\n", err)
		return
	}
}
