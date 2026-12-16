import { useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { art } from "./art.js";
import {
  BatchDialog,
  BulkDialog,
  LookBatchDialog,
  type BulkField,
} from "./batch.js";
import {
  HomeScreenDialog,
  ItemEditor,
  LookEditor,
  Remove,
  SettingsDialog,
} from "./dialogs.js";
import {
  api,
  cells,
  exportPng,
  LAYERS,
  LAYER_KEYS,
  name,
  picture,
  SEASONS,
  src,
  STATUS,
  tiles,
  type Detail,
  type Item,
  type Layer,
  type Look,
  type Match,
  type Need,
  type Options,
  type Season,
  type Status,
  type Tile,
} from "./lib.js";
import "./style.css";

const TABS = { inspo: "灵感库", closet: "我的衣橱", shop: "添置参考" };
type Tab = keyof typeof TABS;
type Popup =
  | { kind: "item"; item: Item }
  | { kind: "batch"; files: File[] }
  | { kind: "bulk"; field: BulkField }
  | { kind: "looks"; files: File[] }
  | { kind: "look"; look: Detail }
  | { kind: "settings" }
  | { kind: "home" };
const local = ["localhost", "127.0.0.1"].includes(location.hostname);
const stored = () => {
  const s = localStorage.getItem("ootd-season");
  return s && Object.hasOwn(SEASONS, s) ? (s as Season) : null;
};

function Stats({ counts }: { counts: Record<Status, number> }) {
  return (
    <span className="stat">
      {(Object.keys(STATUS) as Status[]).map((s) => (
        <span key={s}>
          <i className={"dot " + s} />
          {counts[s]} {STATUS[s]}
        </span>
      ))}
    </span>
  );
}

function AddPhoto({
  label,
  pick,
  multiple,
}: {
  label: string;
  pick: (files: File[]) => void;
  multiple?: boolean;
}) {
  return (
    <label className="btn solid file">
      {label}
      <input
        type="file"
        accept="image/*,.heic,.heif"
        multiple={multiple}
        onChange={(e) => {
          const files = [...(e.target.files ?? [])];
          e.target.value = "";
          if (files.length) pick(files);
        }}
      />
    </label>
  );
}

function Board({ list }: { list: Tile[] }) {
  return (
    <div className="flat">
      {cells(list).map(({ layer, box: [x, y, w, h], tiles }) => (
        <div
          className="cell"
          key={layer}
          style={{
            left: x + "%",
            top: y + "%",
            width: w + "%",
            height: h + "%",
          }}
        >
          {tiles.map((t) => (
            <figure className={"tile " + t.status} key={t.key}>
              <img src={t.image} alt="" />
              <figcaption title={t.label}>{t.label}</figcaption>
            </figure>
          ))}
        </div>
      ))}
    </div>
  );
}

function SlotRow({
  match,
  items,
  choose,
}: {
  match: Match;
  items: Item[];
  choose: (id: string | null | undefined) => void;
}) {
  const [open, setOpen] = useState(false);
  const { slot, item, status } = match;
  const manual = slot.override !== undefined;
  return (
    <div className="slot">
      <button
        className="row"
        aria-expanded={open}
        onClick={() => setOpen(!open)}
      >
        <img
          className={"thumb" + (item ? "" : " ghost")}
          src={
            item
              ? picture(item)
              : art(slot.style_type, slot.color_hex, slot.layer)
          }
          alt=""
        />
        <span className="info">
          <b>{name(item ?? slot)}</b>
          <span className="tags">
            {item && name(item) !== name(slot) && <i>原 {name(slot)}</i>}
            {match.isEquivalent && <i>等价</i>}
            {match.fitDifference && <i>版型 {match.fitDifference}</i>}
            {manual && <i>手选</i>}
          </span>
        </span>
        <span className={"tag " + status}>
          <i className={"dot " + status} />
          {STATUS[status]}
        </span>
      </button>
      {open && (
        <div className="alts">
          {match.candidates.map((c) => {
            const other = items.find((i) => i.id === c.id);
            return (
              other && (
                <button
                  key={c.id}
                  aria-pressed={item?.id === c.id}
                  onClick={() => choose(c.id)}
                >
                  <img src={picture(other)} alt="" />
                  {name(other)}
                  {c.occupied && <small>占用</small>}
                </button>
              )
            );
          })}
          <button
            aria-pressed={slot.override === null}
            onClick={() => choose(null)}
          >
            标为缺失
          </button>
          {manual && (
            <button onClick={() => choose(undefined)}>自动匹配</button>
          )}
        </div>
      )}
    </div>
  );
}

function LookDetail({
  id,
  items,
  version,
  back,
  edit,
  changed,
  fail,
}: {
  id: string;
  items: Item[];
  version: number;
  back: () => void;
  edit: (look: Detail) => void;
  changed: () => void;
  fail: (e: unknown) => void;
}) {
  const [look, set] = useState<Detail>();
  useEffect(() => {
    api<Detail>("looks/" + id)
      .then(set)
      .catch(fail);
  }, [id, version]);
  if (!look) return <p className="progress">加载中…</p>;
  const counts = { hit: 0, alt: 0, miss: 0 };
  for (const m of look.matches) counts[m.status]++;
  const list = tiles(look.matches);
  return (
    <>
      <div className="crumb">
        <button className="link" onClick={back}>
          ← 返回
        </button>
        <span>
          <select
            aria-label="季节"
            value={look.season}
            onChange={(e) =>
              api("looks/" + id, "PATCH", { season: e.target.value })
                .then(changed)
                .catch(fail)
            }
          >
            {Object.entries(SEASONS).map(([k, v]) => (
              <option key={k} value={k}>
                {v}
              </option>
            ))}
          </select>
          <button className="link" onClick={() => edit(look)}>
            编辑拆解
          </button>
        </span>
      </div>
      <div className="detail">
        <img
          className="d-cover"
          src={src(look.preview_image_path)}
          alt="实穿"
        />
        <div className="d-board">
          <div className="board">
            <Board list={list} />
          </div>
          <div className="foot">
            <button className="btn" onClick={() => exportPng(list).catch(fail)}>
              导出 PNG
            </button>
          </div>
        </div>
        <div className="d-list">
          <Stats counts={counts} />
          {LAYER_KEYS.map((layer) => {
            const group = look.matches.filter((m) => m.slot.layer === layer);
            return (
              group.length > 0 && (
                <section className="group" key={layer}>
                  <h3>{LAYERS[layer]}</h3>
                  {group.map((m) => (
                    <SlotRow
                      key={m.slot.id}
                      match={m}
                      items={items}
                      choose={(item) =>
                        api(
                          `slots/${m.slot.id}/override`,
                          item === undefined ? "DELETE" : "PUT",
                          item === undefined
                            ? undefined
                            : { wardrobe_item_id: item },
                        )
                          .then(changed)
                          .catch(fail)
                      }
                    />
                  ))}
                </section>
              )
            );
          })}
        </div>
      </div>
    </>
  );
}

function Shop({
  season,
  needs,
  looks,
  scan,
  scanning,
  go,
}: {
  season: Season;
  needs: Need[] | null;
  looks: Look[];
  scan: () => void;
  scanning: boolean;
  go: (id: string) => void;
}) {
  const [open, setOpen] = useState<number>();
  return (
    <div className="narrow">
      <div className="head">
        <h1>添置参考</h1>
      </div>
      {!needs ? (
        <div className="empty">
          <button className="btn solid" disabled={scanning} onClick={scan}>
            {scanning ? "扫描中…" : `扫描【${SEASONS[season]}】缺失单品`}
          </button>
        </div>
      ) : !needs.length ? (
        <div className="empty">无缺失</div>
      ) : (
        <div className="shop">
          {needs.map((n, i) => (
            <div className="need" key={i}>
              <button
                aria-expanded={open === i}
                onClick={() => setOpen(open === i ? undefined : i)}
              >
                <span className="rank">{i + 1}</span>
                <img
                  className="thumb"
                  src={art(n.style_type, n.color_hex, n.layer)}
                  alt=""
                />
                <span>
                  <h2>{name(n)}</h2>
                  <span className="muted">
                    {LAYERS[n.layer as Layer]} · {n.lookCount} 套
                  </span>
                  <span className="bar">
                    <i
                      style={{
                        width: (n.lookCount / needs[0].lookCount) * 100 + "%",
                      }}
                    />
                  </span>
                </span>
              </button>
              {open === i && (
                <div className="related">
                  {looks
                    .filter((l) => n.lookIds.includes(l.id))
                    .map((l) => (
                      <button key={l.id} onClick={() => go(l.id)}>
                        <img src={src(l.thumb_image_path)} alt="查看这套" />
                      </button>
                    ))}
                </div>
              )}
            </div>
          ))}
        </div>
      )}
    </div>
  );
}

function App() {
  const [tab, setTab] = useState<Tab>("inspo"),
    [season, setSeason] = useState(stored),
    [options, setOptions] = useState<Options>({ palette: {}, styles: [] }),
    [items, setItems] = useState<Item[]>([]),
    [looks, setLooks] = useState<Look[]>(),
    [lookId, setLook] = useState<string>(),
    [filter, setFilter] = useState<Layer>(),
    [needs, setNeeds] = useState<Need[] | null>(null),
    [popup, setPopup] = useState<Popup>(),
    [version, setVersion] = useState(0),
    [shuffle, setShuffle] = useState(0),
    [busy, setBusy] = useState(""),
    [picked, setPicked] = useState<string[] | null>(null),
    [error, setError] = useState("");
  const order = useRef<{ key: string; ids: string[] }>({ key: "", ids: [] });
  const scroll = useRef(0);
  const fail = (e: unknown) => setError((e as Error).message);

  useEffect(() => {
    if (!error) return;
    const timer = setTimeout(() => setError(""), 3000);
    return () => clearTimeout(timer);
  }, [error]);
  useEffect(() => {
    if (season) return;
    api("settings")
      .then((s) => setSeason(s.season))
      .catch(() => setSeason("spring_autumn"));
  }, []);
  useEffect(() => {
    api<Options>("options").then(setOptions).catch(fail);
    api<Item[]>("wardrobe").then(setItems).catch(fail);
  }, [version]);
  // 新的乱序只在打开、换季、切回灵感库或点打乱时产生；从详情返回沿用原顺序。
  useEffect(() => {
    if (!season) return;
    let live = true;
    api<Look[]>("looks?season=" + season)
      .then((list) => {
        if (!live) return;
        const key = season + shuffle;
        if (order.current.key === key) {
          const at = (l: Look) => order.current.ids.indexOf(l.id);
          list.sort((a, b) => at(a) - at(b));
        }
        order.current = { key, ids: list.map((l) => l.id) };
        setLooks(list);
      })
      .catch(fail);
    return () => {
      live = false;
    };
  }, [season, shuffle, version]);
  const pending = items.some((i) => i.cutout_status === "pending");
  useEffect(() => {
    if (!pending) return;
    const timer = setInterval(
      () => api<Item[]>("wardrobe").then(setItems).catch(fail),
      1500,
    );
    return () => clearInterval(timer);
  }, [pending]);

  function changed() {
    setNeeds(null);
    setVersion((v) => v + 1);
  }
  function pickSeason(next: Season) {
    localStorage.setItem("ootd-season", next);
    api("settings", "PATCH", { season: next }).catch(fail);
    if (next === season) return;
    setSeason(next);
    setLooks(undefined);
    setLook(undefined);
    setNeeds(null);
  }
  function go(next: Tab) {
    setTab(next);
    setLook(undefined);
    setPicked(null);
    if (next === "inspo") setShuffle((s) => s + 1);
    scrollTo(0, 0);
  }
  function openLook(id: string) {
    scroll.current = scrollY;
    setLook(id);
    requestAnimationFrame(() => scrollTo(0, 0));
  }
  function back() {
    setLook(undefined);
    requestAnimationFrame(() => scrollTo(0, scroll.current));
  }
  async function scan() {
    setBusy("scan");
    try {
      setNeeds(await api<Need[]>("shopping/scan", "POST", { season }));
    } catch (e) {
      fail(e);
    } finally {
      setBusy("");
    }
  }
  const close = () => setPopup(undefined);
  function addFiles(kind: "batch" | "looks", files: File[]) {
    if (files.length > 20) return setError("最多 20 张");
    setPopup({ kind, files });
  }
  const addLook = (
    <AddPhoto label="+ 添加灵感" multiple pick={(f) => addFiles("looks", f)} />
  );
  const addItem = (
    <AddPhoto label="+ 添加单品" multiple pick={(f) => addFiles("batch", f)} />
  );
  function bulkDone() {
    close();
    setPicked(null);
    changed();
  }
  const shown = items.filter((i) => !filter || i.layers.includes(filter));

  return (
    <>
      <header>
        <span className="brand">OOTD</span>
        <div className="season" role="group" aria-label="季节">
          {(Object.keys(SEASONS) as Season[]).map((s) => (
            <button
              key={s}
              aria-pressed={season === s}
              onClick={() => pickSeason(s)}
            >
              {SEASONS[s]}
            </button>
          ))}
        </div>
        <nav>
          {(Object.keys(TABS) as Tab[]).map((t) => (
            <button
              key={t}
              aria-current={tab === t ? "page" : undefined}
              onClick={() => go(t)}
            >
              {TABS[t]}
            </button>
          ))}
        </nav>
        <div className="icons">
          <button
            aria-label="添加到手机桌面"
            title="添加到手机桌面"
            onClick={() => setPopup({ kind: "home" })}
          >
            <svg viewBox="0 0 24 24">
              <path d="M7 3h10v18H7zM12 8v7M8.5 11.5h7" />
            </svg>
          </button>
          {local && (
            <button
              aria-label="识别设置"
              title="识别设置"
              onClick={() => setPopup({ kind: "settings" })}
            >
              <svg viewBox="0 0 24 24">
                <path d="M4 7h10m4 0h2M4 17h2m4 0h10M16 4.5v5M8 14.5v5" />
              </svg>
            </button>
          )}
        </div>
      </header>
      <main>
        {lookId ? (
          <LookDetail
            id={lookId}
            items={items}
            version={version}
            back={back}
            edit={(look) => setPopup({ kind: "look", look })}
            changed={changed}
            fail={fail}
          />
        ) : tab === "inspo" ? (
          !looks ? (
            <p className="progress">加载中…</p>
          ) : !looks.length ? (
            <div className="empty">{addLook}</div>
          ) : (
            <>
              <div className="head">
                <h1>灵感库</h1>
                <span>
                  <button
                    className="shuffle"
                    aria-label="打乱"
                    title="打乱"
                    onClick={() => setShuffle((s) => s + 1)}
                  >
                    ⟳
                  </button>
                  {addLook}
                </span>
              </div>
              <div className="masonry">
                {looks.map((l) => (
                  <button
                    className="look"
                    key={l.id}
                    onClick={() => openLook(l.id)}
                  >
                    <img src={src(l.preview_image_path)} alt="实穿" />
                    <Stats counts={l.counts} />
                  </button>
                ))}
              </div>
            </>
          )
        ) : tab === "closet" ? (
          !items.length ? (
            <div className="empty">{addItem}</div>
          ) : (
            <>
              <div className="head">
                <h1>
                  我的衣橱<sup>{items.length}</sup>
                </h1>
                {addItem}
              </div>
              <div className="chips">
                {[undefined, ...LAYER_KEYS].map((l) => (
                  <button
                    key={l ?? "all"}
                    aria-pressed={filter === l}
                    onClick={() => setFilter(l)}
                  >
                    {l ? LAYERS[l] : "全部"}
                  </button>
                ))}
                <button
                  className="select"
                  onClick={() => setPicked(picked ? null : [])}
                >
                  {picked ? "完成" : "多选"}
                </button>
              </div>
              <div className="grid">
                {shown.map((i) => (
                  <button
                    className="card"
                    key={i.id}
                    aria-pressed={picked ? picked.includes(i.id) : undefined}
                    onClick={() =>
                      picked
                        ? setPicked(
                            picked.includes(i.id)
                              ? picked.filter((id) => id !== i.id)
                              : [...picked, i.id],
                          )
                        : setPopup({ kind: "item", item: i })
                    }
                  >
                    <img src={picture(i)} alt="" />
                    <b>{name(i)}</b>
                    <span className="tags">
                      <i>
                        <span
                          className="sw"
                          style={{ background: i.color_hex }}
                        />
                        {i.color_name}
                      </i>
                      <i>{i.fit}</i>
                      {i.cutout_status === "pending" && <i>抠图中…</i>}
                    </span>
                  </button>
                ))}
              </div>
            </>
          )
        ) : (
          season && (
            <Shop
              key={season}
              season={season}
              needs={needs}
              looks={looks ?? []}
              scan={scan}
              scanning={busy === "scan"}
              go={openLook}
            />
          )
        )}
      </main>
      {picked && tab === "closet" && !lookId && (
        <div className="bulk" role="toolbar" aria-label="批量操作">
          <span>{picked.length} 件</span>
          {(
            [
              ["color", "颜色"],
              ["layers", "功能层"],
              ["fit", "版型"],
            ] as const
          ).map(([field, label]) => (
            <button
              key={field}
              disabled={!picked.length}
              onClick={() => setPopup({ kind: "bulk", field })}
            >
              {label}
            </button>
          ))}
          {picked.length > 0 && (
            <Remove
              key={picked.join()}
              run={() =>
                api("wardrobe/batch", "DELETE", { ids: picked })
                  .then(bulkDone)
                  .catch(fail)
              }
            />
          )}
        </div>
      )}
      {error && (
        <div className="toast" role="alert">
          {error}
        </div>
      )}
      {popup?.kind === "item" && (
        <ItemEditor
          item={popup.item}
          options={options}
          close={close}
          saved={() => {
            close();
            changed();
          }}
          go={(id) => {
            close();
            openLook(id);
          }}
        />
      )}
      {popup?.kind === "batch" && (
        <BatchDialog
          files={popup.files}
          options={options}
          close={close}
          changed={changed}
        />
      )}
      {popup?.kind === "looks" && season && (
        <LookBatchDialog
          files={popup.files}
          season={season}
          options={options}
          close={close}
          changed={changed}
        />
      )}
      {popup?.kind === "bulk" && picked && (
        <BulkDialog
          field={popup.field}
          ids={picked}
          options={options}
          close={close}
          saved={bulkDone}
        />
      )}
      {popup?.kind === "look" && (
        <LookEditor
          look={popup.look}
          options={options}
          close={close}
          saved={(removed) => {
            close();
            if (removed) back();
            changed();
          }}
        />
      )}
      {popup?.kind === "settings" && <SettingsDialog close={close} />}
      {popup?.kind === "home" && <HomeScreenDialog close={close} />}
    </>
  );
}
createRoot(document.getElementById("root")!).render(<App />);
