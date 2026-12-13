package main

import "C"

import (
	"github.com/yetone/magpie/internal/gateway"
	"github.com/yetone/magpie/internal/gui"
)

var gatewayBatch gateway.IOSGatewayBatch

//export MagpieGatewayPending
func MagpieGatewayPending() C.int {
	return C.int(gui.ServedGateway().IOSGatewayPending())
}

//export MagpieGatewayBeginBatch
func MagpieGatewayBeginBatch() C.int {
	return C.int(gatewayBatch.Begin(gui.ServedGateway))
}

//export MagpieGatewayBatchPending
func MagpieGatewayBatchPending() C.int {
	return C.int(gatewayBatch.Pending(gui.ServedGateway))
}

//export MagpieGatewayEndBatch
func MagpieGatewayEndBatch() {
	gatewayBatch.End()
}
