package library

import (
  "errors"
  "strings"
)

func ImportMobileSkill(text string) (*Result, error) {
  if len(text) > skillFileMax || !isText([]byte(text)) || strings.TrimSpace(text) == "" {
    return nil, errors.New("请选择 1 MB 以内的 UTF-8 文本")
  }
  m := parseMeta([]byte(text))
  if m.FrontmatterError != "" || m.Name == "" || m.Description == "" {
    return nil, errors.New("SKILL.md 顶部需要有效的 name 和 description")
  }
  return createSkillWithText(m.Name, m.Description, []string{}, "", nil, text)
}
