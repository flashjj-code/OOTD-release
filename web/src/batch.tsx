import { useEffect, useRef, useState, type PointerEvent } from "react";
import {
  blank,
  ColorField,
  Combo,
  complete,
  garment,
  GarmentFields,
  LayerChips,
  Modal,
  SeasonChips,
  SlotRows,
  suggested,
  toggled,
  useAction,
  type Row,
} from "./dialogs.js";
import {
  api,
  FITS,
  LAYERS,
  name,
  SEASONS,
  src,
  type Garment,
  type Layer,
  type Options,
  type Season,
} from "./lib.js";

type Job = {
  draftId: string;
  status: "queued" | "processing" | "ready" | "failed";
  error: string | null;
  preview_image_path: string | null;
  cutout_image_path: string | null;
  suggestion: any;
  pieces: any[];
  savedIds: string[];
};
type Batch = { batchId: string; items: Job[] };
type Piece = Garment & { key: string; layers: Layer[]; bbox: number[] };
type Corner = "move" | "start" | "end";
type Status = Job["status"];
const settled = (j: { status: Status }) =>
  j.status === "ready" || j.status === "failed";
const progress = (j: { status: Status; error: string | null }) =>
  j.status === "queued"
    ? "排队中"
    : j.status === "processing"
      ? "处理中…"
      : (j.error ?? "就绪");
const ready = (p: Piece) => !!p.layers.length && complete(p);

/** 整个请求上限 25 MiB，手机原图很容易超，按大小拆成多个批次。 */
function chunks(files: File[]) {
  const list: File[][] = [[]];
  let size = 0;
  for (const file of files) {
    if (list.at(-1)!.length && size + file.size > 24 * 1024 * 1024) {
      list.push([]);
      size = 0;
    }
    list.at(-1)!.push(file);
    size += file.size;
  }
  return list;
}

const round = (n: number) => Math.round(n * 1e4);
const clamp = (n: number, min: number, max: number) =>
  Math.min(Math.max(n, min), max);
/** 归一化框保持在图内；start/end 分别是拖左上角、右下角。 */
function shift([x, y, w, h]: number[], dx: number, dy: number, corner: Corner) {
  if (corner === "move") {
    x = clamp(x + dx, 0, 1 - w);
    y = clamp(y + dy, 0, 1 - h);
  } else if (corner === "end") {
    w = clamp(w + dx, 0.05, 1 - x);
    h = clamp(h + dy, 0.05, 1 - y);
  } else {
    const nx = clamp(x + dx, 0, x + w - 0.05),
      ny = clamp(y + dy, 0, y + h - 0.05);
    w += x - nx;
    h += y - ny;
    x = nx;
    y = ny;
  }
  const left = round(x),
    top = round(y);
  return [
    left / 1e4,
    top / 1e4,
    Math.min(round(w), 1e4 - left) / 1e4,
    Math.min(round(h), 1e4 - top) / 1e4,
  ];
}

/** 按大小分块上传再轮询，直到每张图都识别完；灵感与单品批量共用。 */
function useBatches<
  B extends {
    batchId: string;
    items: { status: Status; error: string | null }[];
  },
>(
  files: File[],
  path: string,
  mode: "single" | "multi" | null,
  fail: (message: string) => void,
) {
  const [batches, setBatches] = useState<B[]>([]);
  const [uploading, setUploading] = useState(true);
  useEffect(() => {
    let live = true;
    setBatches([]);
    setUploading(true);
    (async () => {
      for (const chunk of chunks(files)) {
        while (live) {
          const body = new FormData();
          for (const file of chunk) body.append("files", file);
          if (mode) body.append("mode", mode);
          try {
            const batch = await api<B>(path, "POST", body);
            if (live) setBatches((list) => [...list, batch]);
            break;
          } catch (e) {
            const message = (e as Error).message;
            if (message !== "队列已满") {
              if (live) fail(message);
              break;
            }
            await new Promise((r) => setTimeout(r, 3000));
          }
        }
      }
      if (live) setUploading(false);
    })();
    return () => {
      live = false;
    };
  }, [mode]);
  const waiting = batches.some((b) => b.items.some((j) => !settled(j)));
  useEffect(() => {
    if (!waiting) return;
    let live = true;
    const timer = setInterval(async () => {
      try {
        const fresh = await Promise.all(
          batches.map((b) => api<B>(path + "/" + b.batchId)),
        );
        if (live)
          setBatches((list) =>
            list.map((b) => fresh.find((f) => f.batchId === b.batchId) ?? b),
          );
      } catch (e) {
        if (live) fail((e as Error).message);
      }
    }, 800);
    return () => {
      live = false;
      clearInterval(timer);
    };
  }, [waiting, batches.length]);
  return { batches, setBatches, uploading };
}

function Boxes({
  image,
  pieces,
  active,
  select,
  move,
}: {
  image: string;
  pieces: Piece[];
  active?: string;
  select: (key: string) => void;
  move: (key: string, bbox: number[]) => void;
}) {
  const ref = useRef<HTMLDivElement>(null);
  const drag = useRef<{
    key: string;
    corner: Corner;
    x: number;
    y: number;
    box: number[];
  } | null>(null);
  function down(e: PointerEvent, p: Piece, corner: Corner) {
    e.preventDefault();
    e.stopPropagation();
    ref.current!.setPointerCapture(e.pointerId);
    drag.current = {
      key: p.key,
      corner,
      x: e.clientX,
      y: e.clientY,
      box: p.bbox,
    };
    select(p.key);
  }
  return (
    <div className="boxes">
      <div
        ref={ref}
        onPointerMove={(e) => {
          const d = drag.current;
          if (!d) return;
          const r = ref.current!.getBoundingClientRect();
          move(
            d.key,
            shift(
              d.box,
              (e.clientX - d.x) / r.width,
              (e.clientY - d.y) / r.height,
              d.corner,
            ),
          );
        }}
        onPointerUp={() => (drag.current = null)}
        onPointerCancel={() => (drag.current = null)}
      >
        <img src={image} alt="" draggable={false} />
        {pieces.map((p, i) => (
          <div
            key={p.key}
            className={p.key === active ? "box on" : "box"}
            role="button"
            tabIndex={0}
            aria-label={"框 " + (i + 1)}
            style={{
              left: p.bbox[0] * 100 + "%",
              top: p.bbox[1] * 100 + "%",
              width: p.bbox[2] * 100 + "%",
              height: p.bbox[3] * 100 + "%",
            }}
            onPointerDown={(e) => down(e, p, "move")}
            onKeyDown={(e) => {
              const step = {
                ArrowLeft: [-0.01, 0],
                ArrowRight: [0.01, 0],
                ArrowUp: [0, -0.01],
                ArrowDown: [0, 0.01],
              }[e.key];
              if (!step) return;
              e.preventDefault();
              select(p.key);
              move(
                p.key,
                shift(p.bbox, step[0], step[1], e.shiftKey ? "end" : "move"),
              );
            }}
          >
            <b>{i + 1}</b>
            <i className="nw" onPointerDown={(e) => down(e, p, "start")} />
            <i className="se" onPointerDown={(e) => down(e, p, "end")} />
          </div>
        ))}
      </div>
    </div>
  );
}

export function BatchDialog({
  files,
  options,
  close,
  changed,
}: {
  files: File[];
  options: Options;
  close: () => void;
  changed: () => void;
}) {
  const { error, setError, busy, act } = useAction();
  const [mode, setMode] = useState<"single" | "multi">("single"),
    [edits, setEdits] = useState<Record<string, Piece[]>>({}),
    [skipped, setSkipped] = useState<string[]>([]),
    [open, setOpen] = useState<string | null>();
  const { batches, setBatches, uploading } = useBatches<Batch>(
    files,
    "wardrobe/batches",
    mode,
    setError,
  );

  const jobs = batches.flatMap((b) => b.items);
  const left = jobs.filter(
    (j) => !j.savedIds.length && !skipped.includes(j.draftId),
  );
  function piecesOf(job: Job): Piece[] {
    if (edits[job.draftId]) return edits[job.draftId];
    if (!settled(job)) return [];
    const list = mode === "multi" ? job.pieces : [job.suggestion];
    return list.map((s, i) => ({
      ...blank,
      layers: [],
      bbox: [0, 0, 1, 1],
      ...suggested(s, options.palette),
      key: job.draftId + i,
    }));
  }
  const confirmable = (job: Job) => {
    const pieces = piecesOf(job);
    return !!(
      job.preview_image_path &&
      pieces.length &&
      pieces.every(ready) &&
      new Set(pieces.map((p) => p.bbox.join())).size === pieces.length
    );
  };
  const count = left
    .filter(confirmable)
    .reduce((n, j) => n + piecesOf(j).length, 0);
  const replace = (job: Job, pieces: Piece[]) =>
    setEdits((all) => ({ ...all, [job.draftId]: pieces }));
  const patch = (job: Job, key: string, change: Partial<Piece>) =>
    setEdits((all) => ({
      ...all,
      [job.draftId]: (all[job.draftId] ?? piecesOf(job)).map((p) =>
        p.key === key ? { ...p, ...change } : p,
      ),
    }));
  function addBox(job: Job) {
    const pieces = piecesOf(job);
    // 每个新框错开一点，服务端不接受两个完全相同的框。
    const at = 0.05 + pieces.length * 0.04;
    const key = job.draftId + crypto.getRandomValues(new Uint32Array(1))[0];
    replace(job, [
      ...pieces,
      { ...blank, layers: [], bbox: [at, at, 0.4, 0.4], key },
    ]);
    setOpen(key);
  }
  const fields = (job: Job, p: Piece) => (
    <GarmentFields
      value={p}
      layers={p.layers}
      options={options}
      change={(change) => patch(job, p.key, change)}
      toggle={(l) => patch(job, p.key, { layers: toggled(p.layers, l) })}
    />
  );
  const confirm = () =>
    act(async () => {
      let rest = left.length;
      try {
        for (const batch of batches) {
          const selected = batch.items.filter(
            (j) => left.includes(j) && confirmable(j),
          );
          if (!selected.length) continue;
          await api(`wardrobe/batches/${batch.batchId}/confirm`, "POST", {
            items: selected.map((job) => {
              const pieces = piecesOf(job).map((p) => ({
                ...garment(p),
                layers: p.layers,
                ...(mode === "multi" && { bbox: p.bbox }),
              }));
              return mode === "multi"
                ? { draftId: job.draftId, pieces }
                : { draftId: job.draftId, ...pieces[0] };
            }),
          });
          rest -= selected.length;
          const done = selected.map((j) => j.draftId);
          setBatches((list) =>
            list.map((b) => ({
              ...b,
              items: b.items.map((j) =>
                done.includes(j.draftId) ? { ...j, savedIds: done } : j,
              ),
            })),
          );
        }
      } finally {
        changed();
      }
      if (!rest && !uploading) close();
    });
  return (
    <Modal
      title={mode === "multi" ? "一图多衣" : "添加单品"}
      dirty={files.length > 1 || Object.keys(edits).length > 0}
      close={close}
    >
      <div className="row">
        <p className="progress" role="status">
          {uploading && !jobs.length
            ? "上传中…"
            : files.length > 1
              ? `${jobs.filter(settled).length}/${files.length}`
              : ""}
        </p>
        <div className="chips" role="group" aria-label="拆分">
          <button
            aria-pressed={mode === "multi"}
            disabled={busy || jobs.some((j) => j.savedIds.length > 0)}
            onClick={() => {
              setEdits({});
              setSkipped([]);
              setOpen(undefined);
              setMode(mode === "multi" ? "single" : "multi");
            }}
          >
            拆多件
          </button>
        </div>
      </div>
      {left.map((job) => {
        const pieces = piecesOf(job);
        const skip = () => setSkipped((s) => [...s, job.draftId]);
        if (mode === "multi") {
          const active =
            pieces.find((p) => p.key === open) ??
            (open === undefined && files.length === 1 ? pieces[0] : undefined);
          return (
            <section className="slot" key={job.draftId}>
              {job.preview_image_path && (
                <Boxes
                  image={src(job.preview_image_path)}
                  pieces={pieces}
                  active={active?.key}
                  select={setOpen}
                  move={(key, bbox) => patch(job, key, { bbox })}
                />
              )}
              <div className="row">
                <span className={"info " + (job.error ? "error" : "muted")}>
                  {progress(job)}
                </span>
                {files.length > 1 && (
                  <button className="link" onClick={skip}>
                    移除
                  </button>
                )}
              </div>
              {settled(job) && job.preview_image_path && (
                <div className="chips">
                  {pieces.map((p, i) => (
                    <button
                      key={p.key}
                      aria-pressed={active?.key === p.key}
                      onClick={() => setOpen(p.key)}
                    >
                      {i + 1} {name(p)}
                      {!ready(p) && " · 待填"}
                    </button>
                  ))}
                  {pieces.length < 12 && (
                    <button onClick={() => addBox(job)}>+ 框</button>
                  )}
                </div>
              )}
              {active && (
                <>
                  {fields(job, active)}
                  <button
                    className="link add"
                    onClick={() => {
                      replace(
                        job,
                        pieces.filter((p) => p.key !== active.key),
                      );
                      setOpen(undefined);
                    }}
                  >
                    移除此框
                  </button>
                </>
              )}
            </section>
          );
        }
        const piece = pieces[0];
        const editable = !!(piece && job.preview_image_path);
        const expanded =
          editable &&
          (open === piece.key || (open === undefined && files.length === 1));
        const image = job.cutout_image_path || job.preview_image_path;
        return (
          <div className="slot" key={job.draftId}>
            <div className="row">
              {image ? (
                <img className="thumb" src={src(image)} alt="" />
              ) : (
                <span className="thumb" />
              )}
              <div className="info">
                <b>{(piece && name(piece)) || "—"}</b>
                <div className={job.error ? "error" : "muted"}>
                  {editable && !job.error && piece.layers.length
                    ? piece.layers.map((l) => LAYERS[l]).join(" · ")
                    : progress(job)}
                  {editable && !ready(piece) && " · 待填"}
                </div>
              </div>
              {editable && (
                <button
                  className="link"
                  aria-expanded={expanded}
                  onClick={() => setOpen(expanded ? null : piece.key)}
                >
                  {expanded ? "收起" : "修改"}
                </button>
              )}
              {files.length > 1 && (
                <button className="link" onClick={skip}>
                  移除
                </button>
              )}
            </div>
            {expanded && (
              <>
                <div className="photo">
                  <img src={src(image!)} alt="" />
                </div>
                {fields(job, piece)}
              </>
            )}
          </div>
        );
      })}
      {error && <p className="error">{error}</p>}
      <div className="foot">
        <button
          className="btn solid"
          disabled={busy || !count}
          onClick={confirm}
        >
          {busy ? "入库中…" : count > 1 ? `确认入库 ${count} 件` : "确认入库"}
        </button>
      </div>
    </Modal>
  );
}

export type BulkField = "color" | "layers" | "fit";

export function BulkDialog({
  field,
  ids,
  options,
  close,
  saved,
}: {
  field: BulkField;
  ids: string[];
  options: Options;
  close: () => void;
  saved: () => void;
}) {
  const { error, busy, act } = useAction();
  const [color, setColor] = useState({ color_name: "", color_hex: "#26262a" }),
    [layers, setLayers] = useState<Layer[]>([]),
    [fit, setFit] = useState("");
  const changes =
    field === "color"
      ? color.color_name.trim() && color
      : field === "layers"
        ? layers.length > 0 && { layers }
        : fit.trim() && { fit };
  return (
    <Modal
      title={{ color: "改颜色", layers: "改功能层", fit: "改版型" }[field]}
      dirty={!!changes}
      close={close}
    >
      {field === "color" ? (
        <ColorField
          value={color}
          options={options}
          change={(p) => setColor((c) => ({ ...c, ...p }))}
        />
      ) : field === "layers" ? (
        <div className="bulk-layers">
          <LayerChips
            layers={layers}
            toggle={(l) => setLayers(toggled(layers, l))}
          />
        </div>
      ) : (
        <Combo label="版型" value={fit} options={FITS} change={setFit} />
      )}
      {error && <p className="error">{error}</p>}
      <div className="foot">
        <button
          className="btn solid"
          disabled={busy || !changes}
          onClick={() =>
            act(async () => {
              await api("wardrobe/batch", "PATCH", { ids, changes });
              saved();
            })
          }
        >
          应用到 {ids.length} 件
        </button>
      </div>
    </Modal>
  );
}

type LookJob = {
  draftId: string;
  status: Status;
  error: string | null;
  preview_image_path: string | null;
  thumb_image_path: string | null;
  season: Season | null;
  slots: unknown[];
  savedIds: string[];
};
type LookBatch = { batchId: string; items: LookJob[] };
type Sketch = { season: Season; rows: Row[] };

export function LookBatchDialog({
  files,
  season,
  options,
  close,
  changed,
}: {
  files: File[];
  season: Season;
  options: Options;
  close: () => void;
  changed: () => void;
}) {
  const { error, setError, busy, act } = useAction();
  const { batches, setBatches, uploading } = useBatches<LookBatch>(
    files,
    "looks/batches",
    null,
    setError,
  );
  const [edits, setEdits] = useState<Record<string, Sketch>>({}),
    [skipped, setSkipped] = useState<string[]>([]),
    [open, setOpen] = useState<string | null>();

  const jobs = batches.flatMap((b) => b.items);
  const left = jobs.filter(
    (j) => !j.savedIds.length && !skipped.includes(j.draftId),
  );
  const sketch = (job: LookJob): Sketch =>
    edits[job.draftId] ?? {
      season: job.season ?? season,
      rows: settled(job)
        ? job.slots.map((s, i) => ({
            ...blank,
            layer: "outer" as Layer,
            ...suggested(s, options.palette),
            key: job.draftId + i,
          }))
        : [],
    };
  const change = (job: LookJob, next: Partial<Sketch>) =>
    setEdits((all) => ({ ...all, [job.draftId]: { ...sketch(job), ...next } }));
  const confirmable = (job: LookJob) => {
    const { rows } = sketch(job);
    return !!(job.preview_image_path && rows.length && rows.every(complete));
  };
  const count = left.filter(confirmable).length;
  const confirm = () =>
    act(async () => {
      let rest = left.length;
      try {
        for (const batch of batches) {
          const selected = batch.items.filter(
            (j) => left.includes(j) && confirmable(j),
          );
          if (!selected.length) continue;
          await api(`looks/batches/${batch.batchId}/confirm`, "POST", {
            items: selected.map((job) => {
              const { season, rows } = sketch(job);
              return {
                draftId: job.draftId,
                season,
                slots: rows.map((r) => ({ ...garment(r), layer: r.layer })),
              };
            }),
          });
          rest -= selected.length;
          const done = selected.map((j) => j.draftId);
          setBatches((list) =>
            list.map((b) => ({
              ...b,
              items: b.items.map((j) =>
                done.includes(j.draftId) ? { ...j, savedIds: done } : j,
              ),
            })),
          );
        }
      } finally {
        changed();
      }
      if (!rest && !uploading) close();
    });

  return (
    <Modal
      title="添加灵感"
      dirty={files.length > 1 || Object.keys(edits).length > 0}
      close={close}
    >
      <p className="progress" role="status">
        {uploading && !jobs.length
          ? "上传中…"
          : files.length > 1
            ? `${jobs.filter(settled).length}/${files.length}`
            : ""}
      </p>
      {left.map((job) => {
        const { season: picked, rows } = sketch(job);
        const editable = settled(job) && !!job.preview_image_path;
        const expanded =
          editable &&
          (open === job.draftId || (open === undefined && files.length === 1));
        return (
          <section className="slot" key={job.draftId}>
            <div className="row">
              {job.thumb_image_path ? (
                <img className="thumb" src={src(job.thumb_image_path)} alt="" />
              ) : (
                <span className="thumb" />
              )}
              <div className="info">
                <b>
                  {editable ? `${SEASONS[picked]} · ${rows.length} 件` : "—"}
                </b>
                <div className={job.error ? "error" : "muted"}>
                  {progress(job)}
                  {editable && !confirmable(job) && " · 待填"}
                </div>
              </div>
              {editable && (
                <button
                  className="link"
                  aria-expanded={expanded}
                  onClick={() => setOpen(expanded ? null : job.draftId)}
                >
                  {expanded ? "收起" : "修改"}
                </button>
              )}
              {files.length > 1 && (
                <button
                  className="link"
                  onClick={() => setSkipped((l) => [...l, job.draftId])}
                >
                  移除
                </button>
              )}
            </div>
            {expanded && (
              <>
                <div className="photo">
                  <img src={src(job.preview_image_path!)} alt="" />
                </div>
                <SeasonChips
                  value={picked}
                  change={(next) => change(job, { season: next })}
                />
                <SlotRows
                  rows={rows}
                  options={options}
                  change={(next) => change(job, { rows: next })}
                />
              </>
            )}
          </section>
        );
      })}
      {error && <p className="error">{error}</p>}
      <div className="foot">
        <button
          className="btn solid"
          disabled={busy || !count}
          onClick={confirm}
        >
          {busy ? "入库中…" : count > 1 ? `确认入库 ${count} 套` : "确认入库"}
        </button>
      </div>
    </Modal>
  );
}
