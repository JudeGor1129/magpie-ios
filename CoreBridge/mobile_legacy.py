from pathlib import Path


def apply(root: Path) -> None:
  path: Path = root / "internal/pii/guard/coreml/coreml_darwin.go"
  source: str = path.read_text()

  def replace(old: str, new: str) -> None:
    nonlocal source
    if source.count(old) != 1:
      raise RuntimeError(f"Expected one {old!r} in {path}")
    source = source.replace(old, new)

  plan: str = "@available(iOS 17.4, macOS 14.4, *)"
  for old, new in (("@available(macOS 13, *)", "@available(iOS 16.0, macOS 13.0, *)"),
                   ("@available(macOS 14.4, *)", plan)):
    if source.count(old) + source.count(new) != 1:
      raise RuntimeError(f"Unexpected availability check for {old} in {path}")
    source = source.replace(old, new)

  replace("API_AVAILABLE(macos(14.4))\nstatic void gmlWalk(",
          "API_AVAILABLE(ios(17.4), macos(14.4))\nstatic void gmlWalk(")
  guard: str = f"if ({plan}) {{"
  replace(guard, guard + '\n\t\t\tif (![MLComputePlan respondsToSelector:@selector(loadContentsOfURL:configuration:completionHandler:)]) {\n'
                         '\t\t\t\treturn strdup("CoreML compute plan unavailable");\n\t\t\t}')
  replace("the compute plan needs macOS 14.4", "the compute plan needs iOS 17.4 or macOS 14.4")
  path.write_text(source)
