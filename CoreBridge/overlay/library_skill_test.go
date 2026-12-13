package library

import (
  "os"
  "path/filepath"
  "strings"
  "testing"
)

func TestIOSLibrarySkillImport(t *testing.T) {
  sandbox(t)
  const text = "---\nname: device-sample\ndescription: 本机技能\nargument-hint: topic\n---\n\n## 内容\n\n示例 $1\n"
  if _, err := ImportMobileSkill(text); err != nil {
    t.Fatal(err)
  }
  v, err := Read(nil)
  if err != nil {
    t.Fatal(err)
  }
  if len(v.Skills) != 1 || v.Skills[0].Name != "device-sample" || len(v.Skills[0].Agents) != 0 {
    t.Fatalf("unexpected skill or agent links: %+v", v.Skills)
  }
  if _, err := ImportMobileSkill(text + "changed"); err == nil {
    t.Fatal("import overwrote a skill with the same name")
  }
  b, err := os.ReadFile(filepath.Join(skillDir("device-sample"), "SKILL.md"))
  if err != nil || string(b) != text {
    t.Fatalf("lost original front matter or body: %v, %q", err, b)
  }
}

func TestIOSLibrarySkillInvalidInput(t *testing.T) {
  sandbox(t)
  const valid = "---\nname: device-bad\ndescription: sample\n---\n"
  for i, text := range []string{
    "", "plain text", "---\nname: device-bad\n---\n", "---\ndescription: sample\n---\n",
    "---\nname: [\ndescription: sample\n---\n", strings.Replace(valid, "device-bad", "../bad", 1),
    valid + "\x00", valid + "\xff", valid + strings.Repeat("x", skillFileMax),
  } {
    if _, err := ImportMobileSkill(text); err == nil {
      t.Errorf("accepted invalid skill %d", i)
    }
  }
  if _, err := os.Lstat(skillDir("device-bad")); !os.IsNotExist(err) {
    t.Fatalf("invalid input left a skill folder: %v", err)
  }
}
