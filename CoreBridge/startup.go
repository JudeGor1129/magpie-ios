package main

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/yetone/magpie/internal/agent"
	"github.com/yetone/magpie/internal/backup"
	"github.com/yetone/magpie/internal/catalog"
	"github.com/yetone/magpie/internal/davsync"
	"github.com/yetone/magpie/internal/gateway"
	"github.com/yetone/magpie/internal/library"
	"github.com/yetone/magpie/internal/netproxy"
	"github.com/yetone/magpie/internal/plugin"
	"github.com/yetone/magpie/internal/pluginrt"
	"github.com/yetone/magpie/internal/provider"
	"github.com/yetone/magpie/internal/settings"
)

var installNetwork sync.Once

func initializeCore() error {
	installNetwork.Do(netproxy.Install)
	plugin.SetIOSNPMInstaller(installIOSMarketplacePlugin)
	plugin.ResumeIOSWorkers()
	settings.Migrate()
	plugin.ServePages(true)
	gateway.Version = iosCoreVersion
	gateway.Serves = "web"
	plugin.MagpieVersion = gateway.Version
	if _, err := pluginrt.Settle(); err != nil {
		return errors.New("cannot initialize built-in plugin settings")
	}
	if _, err := pluginrt.Refresh(); err != nil {
		return errors.New("cannot start built-in core plugins")
	}
	if _, err := provider.FoldCopies(); err != nil {
		return errors.New("cannot migrate provider records")
	}
	if err := provider.HealRenamed(); err != nil {
		return errors.New("cannot migrate provider references")
	}
	if _, err := provider.CarryNativeFetch(); err != nil {
		return errors.New("cannot migrate web search settings")
	}
	catalog.Changed = agent.SyncCatalogSoon
	gateway.StandIn = agent.StandIn
	gateway.DesktopListCheck = agent.SyncCatalogSoon
	gateway.SetToGroup = agent.SetToGroup
	gateway.ClassifierStandIn = agent.ClassifierStandIn
	gateway.ClaudeSubagent = agent.ClaudeSubagent
	gateway.CodexOwnOnly = agent.CodexOwnOnly
	gateway.HubSearchOff = agent.HubSearchOff
	agent.MarkWritten()
	gateway.CodexSideModel = agent.CodexSideModel
	gateway.CodexModelNow = agent.CodexModelNow
	gateway.CodexSideSet = agent.CodexSideSet
	agent.CodexDesktopList = gateway.CodexDesktopCatalog
	gateway.CodexDesktopChanged = agent.SyncCatalogSoon
	gateway.WhileServing = append(gateway.WhileServing, davsync.Run, backup.RunAuto, library.KeepSkillsCurrent)
	gateway.WhileServing = append(gateway.WhileServing, func(ctx context.Context) {
		library.KeepBorrowing(ctx, 30*time.Second)
	})
	gateway.WhileServing = append(gateway.WhileServing, func(ctx context.Context) {
		provider.KeepTimedOffWoken(ctx, agent.SyncCatalogSoon)
	})
	gateway.ArchiveBucket = func() (gateway.Putter, bool) {
		if bucket, ok := davsync.SyncBucket(); ok {
			return bucket, true
		}
		return nil, false
	}
	gateway.WhileServing = append(gateway.WhileServing, gateway.KeepBucketArchiveBounded)
	return nil
}
