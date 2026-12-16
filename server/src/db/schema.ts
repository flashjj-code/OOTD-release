export const schema = `
-- 1. 我的衣橱单品表
CREATE TABLE IF NOT EXISTS wardrobe_items (
  id TEXT PRIMARY KEY,
  style_type TEXT NOT NULL,                 -- 动态款式名（自由文本）
  color_name TEXT NOT NULL,                 -- 预设色名或自定义色名
  color_hex TEXT NOT NULL,                  -- 6 位 Hex（预设色取标准 Hex，自定义色取拾色器 Hex）
  mapped_preset_color TEXT,                 -- 吸附到的 15 预设色名（超出阈值的极端自定义色为 NULL）
  fit TEXT NOT NULL DEFAULT '常规',          -- 版型（仅排序加分与差异提醒）
  original_image_path TEXT NOT NULL,        -- 原图相对路径
  preview_image_path TEXT NOT NULL,         -- 秒出规范预览图（JPEG/WebP，抠图前/失败时直接展示）
  cutout_image_path TEXT,                   -- 异步抠图透明 PNG 路径
  thumb_image_path TEXT NOT NULL,           -- 列表缩略图 WebP
  cutout_status TEXT NOT NULL DEFAULT 'pending' CHECK (cutout_status IN ('pending','done','fallback')),
  created_at TEXT NOT NULL DEFAULT (datetime('now')),
  updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);

-- 1b. 衣橱单品多选功能层关联表（如开衫可同时挂 mid + outer）
CREATE TABLE IF NOT EXISTS wardrobe_item_layers (
  wardrobe_item_id TEXT NOT NULL REFERENCES wardrobe_items(id) ON DELETE CASCADE,
  layer TEXT NOT NULL CHECK (layer IN ('outer','mid','inner','bottom','shoes','bag','accessory')),
  PRIMARY KEY (wardrobe_item_id, layer)
);

-- 2. 灵感库主表（无 title 字段）
CREATE TABLE IF NOT EXISTS looks (
  id TEXT PRIMARY KEY,
  season TEXT NOT NULL CHECK (season IN ('summer','winter','spring_autumn')),
  cover_image_path TEXT NOT NULL,
  preview_image_path TEXT NOT NULL,
  thumb_image_path TEXT NOT NULL,
  created_at TEXT NOT NULL DEFAULT (datetime('now')),
  updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);

-- 3. 灵感拆解槽位表
CREATE TABLE IF NOT EXISTS look_slots (
  id TEXT PRIMARY KEY,
  look_id TEXT NOT NULL REFERENCES looks(id) ON DELETE CASCADE,
  layer TEXT NOT NULL CHECK (layer IN ('outer','mid','inner','bottom','shoes','bag','accessory')),
  style_type TEXT NOT NULL,
  color_name TEXT NOT NULL,
  color_hex TEXT NOT NULL,
  mapped_preset_color TEXT,
  fit TEXT NOT NULL DEFAULT '常规',
  sort_order INTEGER NOT NULL DEFAULT 0
);

-- 4. 用户手动覆盖选择表（slot_id 为主键；删衣走 ON DELETE CASCADE 自动恢复智能匹配）
CREATE TABLE IF NOT EXISTS look_slot_overrides (
  slot_id TEXT PRIMARY KEY REFERENCES look_slots(id) ON DELETE CASCADE,
  wardrobe_item_id TEXT REFERENCES wardrobe_items(id) ON DELETE CASCADE, -- NULL 仅代表用户主动点“标为缺失”
  updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);

-- 5. 系统配置与偏好表
CREATE TABLE IF NOT EXISTS app_settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE INDEX IF NOT EXISTS idx_item_layers_layer ON wardrobe_item_layers(layer);
CREATE INDEX IF NOT EXISTS idx_looks_season ON looks(season);
CREATE INDEX IF NOT EXISTS idx_look_slots_look ON look_slots(look_id);
`;
