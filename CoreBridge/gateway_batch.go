package main

import "C"

import (
	"github.com/yetone/magpie/internal/gateway"
	"github.com/yetone/magpie/internal/gui"
)

//export MagpieGatewayPending
func MagpieGatewayPending() C.int {
	return C.int(gui.ServedGateway().IOSGatewayPending())
}

//export MagpieGatewayBeginBatch
func MagpieGatewayBeginBatch() C.int {
	return C.int(gateway.IOSGatewayBeginBatch(gui.ServedGateway))
}

//export MagpieGatewayBatchPending
func MagpieGatewayBatchPending() C.int {
	return C.int(gateway.IOSGatewayBatchPending(gui.ServedGateway))
}

//export MagpieGatewayEndBatch
func MagpieGatewayEndBatch() {
	gateway.IOSGatewayEndBatch()
}
