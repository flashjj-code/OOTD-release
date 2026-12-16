import { useEffect, useRef, useState, type ReactNode } from "react";
import qrcode from "qrcode-generator";
import { art } from "./art.js";
import {
  api,
  FITS,
  LAYERS,
  LAYER_KEYS,
  name,
  picture,
  SEASONS,
  src,
  type Detail,
  type Garment,
  type Item,
  type Layer,
  type Options,
  type Season,
  type Slot,
} from "./lib.js";

export function Modal({
  title,
  dirty,
  close,
  children,
}: {
  title: string;
  dirty?: boolean;
  close: () => void;
  children: ReactNode;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  useEffect(() => ref.current!.showModal(), []);
  return (
    <dialog
      ref={ref}
      aria-label={title}
      onCancel={(e) => {
        e.preventDefault();
        close();
      }}
      onMouseDown={(e) => {
        if (e.target === ref.current && !dirty) {
          e.preventDefault();
          close();
        }
      }}
    >
      <div className="sheet">
        <button className="x" aria-label="关闭" onClick={close}>
          ×
        </button>
        <h2>{title}</h2>
        {children}
      </div>
    </dialog>
  );
}

/** 删除需点两次，避免再弹一层确认框。 */
export function Remove({ run }: { run: () => void }) {
  const [armed, arm] = useState(false);
  return (
    <button className="danger" onClick={() => (armed ? run() : arm(true))}>
      {armed ? "确认删除" : "删除"}
    </button>
  );
}

/** 可选可打字：聚焦时清空以展开全部选项，没改就还原。 */
export function Combo({
  label,
  value,
  options,
  change,
}: {
  label: string;
  value: string;
  options: string[];
  change: (value: string) => void;
}) {
  const [focused, focus] = useState<string | null>(null);
  return (
    <div className="field">
      <label>{label}</label>
      <input
        aria-label={label}
        list={"list-" + label}
        maxLength={80}
        autoComplete="off"
        value={focused ?? value}
        placeholder={value || label}
        onFocus={() => focus("")}
        onBlur={() => focus(null)}
        onChange={(e) => {
          focus(e.target.value);
          if (e.target.value) change(e.target.value);
        }}
      />
      <datalist id={"list-" + label}>
        {options.map((o) => (
          <option key={o} value={o} />
        ))}
      </datalist>
    </div>
  );
}

export function LayerChips({
  layers,
  toggle,
}: {
  layers: Layer[];
  toggle: (layer: Layer) => void;
}) {
  return (
    <div className="chips" role="group" aria-label="功能层">
      {LAYER_KEYS.map((l) => (
        <button
          key={l}
          aria-pressed={layers.includes(l)}
          onClick={() => toggle(l)}
        >
          {LAYERS[l]}
        </button>
      ))}
    </div>
  );
}

export function ColorField({
  value,
  options,
  change,
}: {
  value: Pick<Garment, "color_name" | "color_hex">;
  options: Options;
  change: (patch: Partial<Garment>) => void;
}) {
  const preset = Object.hasOwn(options.palette, value.color_name);
  return (
    <div className="field">
      <label>颜色</label>
      <div>
        <div className="colors">
          {Object.entries(options.palette).map(([n, hex]) => (
            <button
              key={n}
              title={n}
              aria-label={n}
              aria-pressed={value.color_name === n}
              style={{ background: hex }}
              onClick={() => change({ color_name: n, color_hex: hex })}
            />
          ))}
        </div>
        <div className="custom">
          <input
            type="color"
            aria-label="自定义选色"
            value={value.color_hex}
            onChange={(e) =>
              change({
                color_hex: e.target.value,
                color_name: preset ? "" : value.color_name,
              })
            }
          />
          <input
            aria-label="颜色名"
            placeholder="颜色名"
            maxLength={80}
            value={value.color_name}
            onChange={(e) =>
              change({
                color_name: e.target.value,
                color_hex: options.palette[e.target.value] ?? value.color_hex,
              })
            }
          />
        </div>
      </div>
    </div>
  );
}

export function GarmentFields({
  value,
  layers,
  toggle,
  options,
  change,
}: {
  value: Garment;
  layers: Layer[];
  toggle: (layer: Layer) => void;
  options: Options;
  change: (patch: Partial<Garment>) => void;
}) {
  return (
    <>
      <LayerChips layers={layers} toggle={toggle} />
      <Combo
        label="款式"
        value={value.style_type}
        options={options.styles}
        change={(style_type) => change({ style_type })}
      />
      <ColorField value={value} options={options} change={change} />
      <Combo
        label="版型"
        value={value.fit}
        options={FITS}
        change={(fit) => change({ fit })}
      />
    </>
  );
}

export const blank: Garment = {
  style_type: "",
  color_name: "",
  color_hex: "#26262a",
  fit: "常规",
};
export const complete = (g: Garment) =>
  !!(g.style_type.trim() && g.color_name.trim() && g.fit.trim());
export const garment = (g: Garment) => ({
  style_type: g.style_type,
  color_name: g.color_name,
  color_hex: g.color_hex,
  fit: g.fit,
});

/** 模型给的颜色名不在预设里时没有色值，清空让人点选，避免默认成黑色。 */
export function suggested(s: any, palette: Options["palette"]) {
  const color_hex = s?.color_name && palette[s.color_name];
  return {
    ...s,
    color_name: color_hex ? s.color_name : "",
    ...(color_hex && { color_hex }),
  };
}

export function useAction() {
  const [error, setError] = useState(""),
    [busy, setBusy] = useState(false);
  async function act(run: () => Promise<unknown>) {
    if (busy) return;
    setBusy(true);
    setError("");
    try {
      await run();
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  }
  return { error, setError, busy, act };
}

type Used = {
  id: string;
  thumb_image_path: string;
  status: "hit" | "alt" | "manual";
};
const USED = { hit: "命中", alt: "平替", manual: "手选" };

export const toggled = (layers: Layer[], l: Layer) =>
  layers.includes(l) ? layers.filter((x) => x !== l) : [...layers, l];

export function ItemEditor({
  item,
  options,
  close,
  saved,
  go,
}: {
  item: Item;
  options: Options;
  close: () => void;
  saved: () => void;
  go: (lookId: string) => void;
}) {
  const { error, setError, busy, act } = useAction();
  const [dirty, touch] = useState(false);
  const [data, set] = useState({ ...garment(item), layers: item.layers });
  const [used, setUsed] = useState<Used[]>([]);
  useEffect(() => {
    api<Used[]>("wardrobe/" + item.id + "/looks")
      .then(setUsed)
      .catch((e) => setError(e.message));
  }, []);
  function change(patch: Partial<typeof data>) {
    touch(true);
    set((d) => ({ ...d, ...patch }));
  }
  return (
    <Modal title="修改单品" dirty={dirty} close={close}>
      <div className="photo">
        <img src={picture(item)} alt="" />
      </div>
      <GarmentFields
        value={data}
        layers={data.layers}
        options={options}
        change={change}
        toggle={(l) => change({ layers: toggled(data.layers, l) })}
      />
      {error && <p className="error">{error}</p>}
      <div className="foot">
        <Remove
          run={() =>
            act(async () => {
              await api("wardrobe/" + item.id, "DELETE");
              saved();
            })
          }
        />
        <button
          className="btn solid"
          disabled={busy || !data.layers.length || !complete(data)}
          onClick={() =>
            act(async () => {
              await api("wardrobe/" + item.id, "PUT", {
                ...garment(data),
                layers: data.layers,
              });
              saved();
            })
          }
        >
          保存
        </button>
      </div>
      {used.length > 0 && (
        <div className="used" role="group" aria-label="搭过的灵感">
          {used.map((u) => (
            <button key={u.id} onClick={() => go(u.id)}>
              <img src={src(u.thumb_image_path)} alt="灵感" />
              <span className={"tag " + (u.status === "alt" ? "alt" : "hit")}>
                {USED[u.status]}
              </span>
            </button>
          ))}
        </div>
      )}
    </Modal>
  );
}

export type Row = Garment & { key: string; id?: string; layer: Layer };
export const row = (g: Partial<Row>): Row => ({
  ...blank,
  layer: "outer",
  ...g,
  key: crypto.getRandomValues(new Uint32Array(2)).join("-"),
});

export function SeasonChips({
  value,
  change,
}: {
  value: Season;
  change: (season: Season) => void;
}) {
  return (
    <div className="chips" role="group" aria-label="季节">
      {(Object.keys(SEASONS) as Season[]).map((s) => (
        <button key={s} aria-pressed={value === s} onClick={() => change(s)}>
          {SEASONS[s]}
        </button>
      ))}
    </div>
  );
}

/** 一套灵感的单品：改、删、加；编辑拆解与批量入库共用。 */
export function SlotRows({
  rows,
  options,
  change,
}: {
  rows: Row[];
  options: Options;
  change: (rows: Row[]) => void;
}) {
  const [open, setOpen] = useState<string>();
  const patch = (key: string, p: Partial<Row>) =>
    change(rows.map((r) => (r.key === key ? { ...r, ...p } : r)));
  return (
    <>
      {rows.map((r) => (
        <div className="slot" key={r.key}>
          <div className="row">
            <img
              className="thumb"
              src={art(r.style_type, r.color_hex, r.layer)}
              alt=""
            />
            <div className="info">
              <b>{name(r) || "—"}</b>
              <div className="muted">
                {LAYERS[r.layer]} · {r.fit}
              </div>
            </div>
            <button
              className="link"
              aria-expanded={open === r.key}
              onClick={() => setOpen(open === r.key ? undefined : r.key)}
            >
              {open === r.key ? "收起" : "修改"}
            </button>
            <button
              className="link"
              onClick={() => change(rows.filter((x) => x.key !== r.key))}
            >
              移除
            </button>
          </div>
          {open === r.key && (
            <GarmentFields
              value={r}
              layers={[r.layer]}
              options={options}
              change={(p) => patch(r.key, p)}
              toggle={(layer) => patch(r.key, { layer })}
            />
          )}
        </div>
      ))}
      <button
        className="link add"
        onClick={() => {
          const next = row({});
          change([...rows, next]);
          setOpen(next.key);
        }}
      >
        + 添加单品
      </button>
    </>
  );
}

export function LookEditor({
  look,
  options,
  close,
  saved,
}: {
  look: Detail;
  options: Options;
  close: () => void;
  saved: (removed?: boolean) => void;
}) {
  const { error, busy, act } = useAction();
  const [dirty, touch] = useState(false);
  const [data, set] = useState(() => ({
    season: look.season,
    rows: look.matches.map(({ slot }: { slot: Slot }) =>
      row({ ...garment(slot), id: slot.id, layer: slot.layer }),
    ),
  }));
  function change(next: Partial<typeof data>) {
    touch(true);
    set((d) => ({ ...d, ...next }));
  }
  return (
    <Modal title="编辑拆解" dirty={dirty} close={close}>
      <div className="photo">
        <img src={src(look.preview_image_path)} alt="" />
      </div>
      <SeasonChips
        value={data.season}
        change={(season) => change({ season })}
      />
      <SlotRows
        rows={data.rows}
        options={options}
        change={(rows) => change({ rows })}
      />
      {error && <p className="error">{error}</p>}
      <div className="foot">
        <Remove
          run={() =>
            act(async () => {
              await api("looks/" + look.id, "DELETE");
              saved(true);
            })
          }
        />
        <button
          className="btn solid"
          disabled={busy || !data.rows.length || !data.rows.every(complete)}
          onClick={() =>
            act(async () => {
              await api("looks/" + look.id, "PUT", {
                season: data.season,
                slots: data.rows.map((r) => ({
                  ...garment(r),
                  layer: r.layer,
                  ...(r.id && { id: r.id }),
                })),
              });
              saved();
            })
          }
        >
          保存
        </button>
      </div>
    </Modal>
  );
}

export function SettingsDialog({ close }: { close: () => void }) {
  const { error, busy, act } = useAction();
  const [data, set] = useState<any>(),
    [key, setKey] = useState(""),
    [dirty, touch] = useState(false),
    [result, setResult] = useState("");
  const load = () => api("settings").then(set);
  useEffect(() => {
    act(load);
  }, []);
  function change(p: object) {
    touch(true);
    setResult("");
    set({ ...data, ...p });
  }
  return (
    <Modal title="识别设置" dirty={dirty} close={close}>
      {data && (
        <>
          <div className="field">
            <label>地址</label>
            <input
              aria-label="地址"
              value={data.baseUrl}
              onChange={(e) => change({ baseUrl: e.target.value })}
            />
          </div>
          <div className="field">
            <label>模型</label>
            <input
              aria-label="模型"
              value={data.model}
              onChange={(e) => change({ model: e.target.value })}
            />
          </div>
          <div className="field">
            <label>密钥</label>
            <input
              aria-label="密钥"
              type="password"
              autoComplete="new-password"
              value={key}
              placeholder={data.hasApiKey ? "•••• " + data.keyLast4 : ""}
              onChange={(e) => {
                setKey(e.target.value);
                change({});
              }}
            />
          </div>
          <label className="check">
            <input
              type="checkbox"
              checked={data.enabled}
              onChange={(e) => change({ enabled: e.target.checked })}
            />
            启用识别
          </label>
        </>
      )}
      <p className={error ? "error" : "progress"} role="status">
        {error || result}
      </p>
      <div className="foot">
        <button
          className="btn"
          disabled={busy || dirty || !data}
          onClick={() =>
            act(async () => {
              setResult("连接中…");
              const r = await api("settings/test", "POST");
              setResult(r.ok ? "连接正常" : "连接失败");
            })
          }
        >
          测试连接
        </button>
        <button
          className="btn solid"
          disabled={busy || !dirty}
          onClick={() =>
            act(async () => {
              await api("settings", "PATCH", {
                baseUrl: data.baseUrl,
                model: data.model,
                enabled: data.enabled,
                ...(key && { apiKey: key }),
              });
              await load();
              setKey("");
              touch(false);
              setResult("已保存");
            })
          }
        >
          保存
        </button>
      </div>
    </Modal>
  );
}

export function HomeScreenDialog({ close }: { close: () => void }) {
  const [url, setUrl] = useState("");
  useEffect(() => {
    const local = ["localhost", "127.0.0.1"].includes(location.hostname);
    if (!local) return setUrl(location.origin);
    api("settings")
      .then((s) => {
        // 代理/虚拟网卡地址手机连不上，只取局域网私有网段。
        const lan = s.addresses.find((a: string) =>
          /^(192\.168|10|172\.(1[6-9]|2\d|3[01]))\./.test(a),
        );
        setUrl(`http://${lan ?? s.hostname}:${location.port || 80}`);
      })
      .catch(() => setUrl(location.origin));
  }, []);
  let qr = "";
  if (url) {
    const code = qrcode(0, "M");
    code.addData(url);
    code.make();
    qr = code.createDataURL(5);
  }
  return (
    <Modal title="添加到手机桌面" close={close}>
      {url && (
        <div className="qr">
          <img src={qr} alt="二维码" />
          <span>{url}</span>
        </div>
      )}
      <ol>
        <li>iPhone：Safari → 分享 → 添加到主屏幕</li>
        <li>安卓：Chrome → ⋮ → 添加到主屏幕</li>
      </ol>
    </Modal>
  );
}
