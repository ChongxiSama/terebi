# 已知限制

- **macOS 版（DMG）仅 ad-hoc 签名、未公证**：
  - 首次打开可能被 Gatekeeper 拦截，需在 **系统设置 → 隐私与安全性 → 仍要打开** 放行，或执行 `xattr -cr /Applications/Terebi.app`。
  - 系统分享扩展和 App Group 共享容器在非正式签名下通常不可用。
  - 更新版本后，钥匙串可能会重新请求访问授权或需要重新登录。
