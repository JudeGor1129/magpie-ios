package plugin

import (
	"context"
	"errors"
	"fmt"
	"net"
	"strings"
)

func mobileFailureKind(text string) string {
	if len(text) > 2048 {
		text = text[:2048]
	}
	text = strings.ToLower(text)
	switch {
	case strings.Contains(text, "timeout"), strings.Contains(text, "timed out"), strings.Contains(text, "deadline exceeded"):
		return "请求超时，请检查网络和代理后重试"
	case strings.Contains(text, "network"), strings.Contains(text, "connection"), strings.Contains(text, "fetch failed"), strings.Contains(text, "enotfound"):
		return "网络请求失败，请检查网络和代理"
	case strings.Contains(text, "aborterror"), strings.Contains(text, "cancelled"):
		return "操作已取消"
	case strings.Contains(text, "http 401"), strings.Contains(text, "http 403"), strings.Contains(text, "access_denied"), strings.Contains(text, "invalid_grant"):
		return "服务端拒绝授权，请确认登录方式与账户权限"
	case strings.Contains(text, "http 429"):
		return "服务端限流，请稍后再试"
	case strings.Contains(text, "dependency"), strings.Contains(text, "unsupported"), strings.Contains(text, "not defined"), strings.Contains(text, "not a function"), strings.Contains(text, "referenceerror"), strings.Contains(text, "不支持此依赖"):
		return "插件依赖或运行时接口不受支持"
	case strings.Contains(text, "out of memory"), strings.Contains(text, "memory limit"):
		return "插件运行内存超限"
	case strings.Contains(text, "invalid response"), strings.Contains(text, "syntaxerror"):
		return "插件返回格式异常"
	case strings.Contains(text, "typeerror"):
		return "插件接口或参数类型不匹配"
	case strings.Contains(text, "no callback"):
		return "插件未提供授权回调"
	default:
		return ""
	}
}

func mobileFailure(op, text string) error {
	stage := map[string]string{
		"module": "模块初始化", "providerInit": "服务商初始化", "providerList": "服务商列表加载",
		"providerInfo": "登录方式读取", "providerPrompt": "登录问题读取", "providerValidate": "登录输入校验",
		"providerAuthorize": "浏览器授权启动", "providerCallback": "登录回调", "providerAPIKey": "密钥登录",
		"providerLoad": "服务商加载器执行", "providerFetch": "服务商请求", "providerOptions": "服务商选项加载",
		"list": "工具列表加载", "tool": "工具执行",
	}[op]
	if stage == "" {
		stage = "本机插件执行"
	}
	why := mobileFailureKind(text)
	if why == "" {
		switch op {
		case "providerAuthorize", "providerCallback", "providerAPIKey":
			why = "插件未完成授权，请确认登录方式并重新登录"
		case "module", "providerInit":
			why = "请检查模块入口、配置和所需依赖"
		default:
			why = "请检查插件接口和配置"
		}
	}
	return fmt.Errorf("%s失败：%s", stage, why)
}

func mobileNetworkFailure(err error) error {
	var network net.Error
	switch {
	case errors.Is(err, context.Canceled):
		return context.Canceled
	case errors.Is(err, context.DeadlineExceeded), errors.As(err, &network) && network.Timeout():
		return context.DeadlineExceeded
	default:
		return errors.New("network request failed")
	}
}

func (vm *mobileVM) bindAuth(op string, input any) {
	vm.authScope = nil
	payload, ok := input.(map[string]any)
	if !ok || vm.validationOnly || vm.worker != nil {
		return
	}
	switch op {
	case "providerLoad", "providerFetch", "providerUsage":
		provider := mobileString(payload["provider"])
		key := mobileString(payload["authAccount"])
		if provider != "" && key != "" && ProviderOf(key) == provider {
			vm.authScope = map[string]string{provider: key}
		}
	case "providerList":
		accounts, _ := payload["providerAccounts"].(map[string]any)
		vm.authScope = map[string]string{}
		for id, value := range accounts {
			if key := mobileString(value); key != "" && ProviderOf(key) == id {
				vm.authScope[id] = key
			}
		}
	}
}

func mobileSignInAuth(result map[string]any, fallback string) map[string]any {
	if mobileString(result["type"]) != "success" {
		return nil
	}
	refresh, access := mobileString(result["refresh"]), mobileString(result["access"])
	if strings.TrimSpace(refresh) != "" || strings.TrimSpace(access) != "" {
		auth := map[string]any{"type": "oauth", "refresh": refresh}
		for key, value := range result {
			switch key {
			case "type", "provider", "refresh", "key", "error":
			default:
				auth[key] = value
			}
		}
		return auth
	}
	key := mobileString(result["key"])
	if key == "" {
		key = fallback
	}
	if strings.TrimSpace(key) == "" {
		return nil
	}
	auth := map[string]any{"type": "api", "key": key}
	if metadata, ok := result["metadata"].(map[string]any); ok && len(metadata) != 0 {
		auth["metadata"] = metadata
	}
	return auth
}

func mobileAuthDestination(provider, account, again string, auth map[string]any) string {
	if again == "" || again == NewAccount || ProviderOf(again) != provider || account == again {
		return account
	}
	previous := Auths(provider)[again]
	if previous == nil {
		return account
	}
	who := func(record map[string]any) string {
		meta, _ := record["metadata"].(map[string]any)
		return firstNonEmpty(mobileString(record["accountId"]), mobileString(meta["email"]), mobileString(record["email"]))
	}
	if id := who(auth); id != "" && id == who(previous) {
		old, next := mobileString(previous["uid"]), mobileString(auth["uid"])
		if old == "" || next == "" || old == next {
			return again
		}
	}
	return account
}
