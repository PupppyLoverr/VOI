//! The page side of the browser bridge: a small viewport walker that runs in
//! an isolated JavaScript world (the page cannot see or change it), and the
//! Zig side that turns its result into Desktop DOM nodes.
//!
//! One `Runtime.evaluate` returns the interactive and named elements that
//! intersect the viewport, with their role, accessible name, value, states,
//! CSS-pixel rect (offset through same-origin iframes and open shadow roots)
//! and the index of their nearest collected ancestor. The elements stay in
//! the isolated world under the read's generation, so an action names an
//! element by `(gen, index)` and a stale generation is refused.

const std = @import("std");
const dom = @import("../dom.zig");

/// A function of one name prefix `K` that defines `K+'W'(max, gen)` (the
/// walk) and `K+'A'(gen, i, kind, arg)` (an action) in the isolated world.
/// The caller appends `("K")`; K holds a token made per connection. Sent
/// once per execution context.
///
/// Every string sent back is cut to a fixed length and made well formed
/// (a lone surrogate becomes U+FFFD), so one page string cannot make the
/// reply too big or unparsable. Secret fields (passwords, one-time codes,
/// text drawn as dots) report no value. `point` returns a spot on the
/// element that a click would really reach, or `covered` or `hidden`.
pub const define_js =
    \\((K)=>{const W=window;
    \\const SEL='a[href],button,input,select,textarea,summary,[role],[tabindex],[contenteditable],h1,h2,h3,h4,h5,h6,label,img[alt],iframe,output';
    \\const NT=/^(button|link|heading|label|option|menuitem|menuitemcheckbox|menuitemradio|tab|listitem|treeitem|cell|gridcell|columnheader|rowheader|status|checkbox|radio|switch|other|text|tooltip|alert|img)$/;
    \\const wf=s=>{s=String(s);return typeof s.toWellFormed=='function'?s.toWellFormed():s.replace(/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/g,'\uFFFD')};
    \\const tx=s=>(s||'').replace(/\s+/g,' ').trim().slice(0,120);
    \\function sec(el){if(el.tagName=='INPUT'&&String(el.type).toLowerCase()=='password')return true;
    \\const ac=el.getAttribute('autocomplete');if(ac&&/(^|\s)(current-password|new-password|one-time-code)(\s|$)/i.test(ac.slice(0,200)))return true;
    \\let ts='';try{ts=(el.ownerDocument.defaultView||W).getComputedStyle(el).getPropertyValue('-webkit-text-security')}catch(e){}
    \\return !!ts&&ts!='none'}
    \\function role(el){const r=el.getAttribute('role');if(r&&r.trim())return r.trim().split(/\s+/)[0].toLowerCase();
    \\const t=el.tagName.toLowerCase();
    \\if(t=='a')return 'link';if(t=='button'||t=='summary')return 'button';
    \\if(t=='input'){const y=(el.type||'text').toLowerCase();
    \\if(y=='checkbox'||y=='radio')return y;if(y=='range')return 'slider';if(y=='number')return 'spinbutton';
    \\if(y=='button'||y=='submit'||y=='reset'||y=='image')return 'button';if(y=='hidden')return '';return 'textbox'}
    \\if(t=='select')return el.multiple?'listbox':'combobox';if(t=='textarea')return 'textbox';
    \\if(t=='img')return 'img';if(t=='output')return 'status';if(/^h[1-6]$/.test(t))return 'heading';
    \\if(el.isContentEditable)return 'textbox';return t}
    \\function name(el,r,s){let n=el.getAttribute('aria-label');if(n&&n.trim())return tx(n);
    \\const lb=el.getAttribute('aria-labelledby');if(lb){n=lb.slice(0,1000).split(/\s+/).map(i=>{const e=el.ownerDocument.getElementById(i);return e?e.textContent:''}).join(' ');if(n.trim())return tx(n)}
    \\if(el.labels&&el.labels.length){n=Array.from(el.labels).map(l=>l.innerText).join(' ');if(n.trim())return tx(n)}
    \\n=el.getAttribute('alt')||el.getAttribute('title')||el.getAttribute('placeholder');if(n&&n.trim())return tx(n);
    \\if(el.tagName=='INPUT'&&/^(button|submit|reset)$/.test(el.type))return tx(el.value);
    \\return NT.test(r)&&!s?tx(el.innerText):''}
    \\function val(el,s){if(s)return '';const t=el.tagName;
    \\if(t=='INPUT'){if(/^(password|checkbox|radio|button|submit|reset|image|file|hidden)$/.test(el.type))return '';return String(el.value||'').slice(0,200)}
    \\if(t=='TEXTAREA')return el.value.slice(0,200);
    \\if(t=='SELECT'){const o=el.selectedOptions[0];return o?tx(o.text):''}
    \\if(el.isContentEditable&&!(el.parentElement&&el.parentElement.isContentEditable))return tx(el.innerText);
    \\const v=el.getAttribute('aria-valuenow');return v==null?'':v.slice(0,40)}
    \\function par(el,ix){let p=el;for(let k=0;k<64;k++){p=p.parentNode;if(!p)return -1;
    \\if(p.nodeType==11)p=p.host;else if(p.nodeType==9)p=p.defaultView&&p.defaultView.frameElement;
    \\if(!p)return -1;const i=ix.get(p);if(i!==undefined)return i}return -1}
    \\W[K+'W']=(max,gen)=>{const vw=innerWidth,vh=innerHeight,out=[],els=[],ix=new Map();
    \\const fe=document.activeElement;
    \\function scan(root,ox,oy,d){for(const el of root.querySelectorAll('*')){if(out.length>=max)return;
    \\if(el.matches(SEL))add(el,ox,oy);
    \\if(el.shadowRoot&&d<8)scan(el.shadowRoot,ox,oy,d+1);
    \\if(el.tagName=='IFRAME'&&d<8){let doc=null;try{doc=el.contentDocument}catch(e){}
    \\if(doc){const r=el.getBoundingClientRect();scan(doc,ox+r.left+el.clientLeft,oy+r.top+el.clientTop,d+1)}}}}
    \\function add(el,ox,oy){const r=el.getBoundingClientRect();
    \\if(r.width<=0||r.height<=0)return;const x=r.left+ox,y=r.top+oy;
    \\if(x+r.width<=0||y+r.height<=0||x>=vw||y>=vh)return;
    \\if(el.checkVisibility&&!el.checkVisibility({checkVisibilityCSS:true}))return;
    \\const t=el.tagName;if(t=='LABEL'&&el.control)return;
    \\let ro=role(el).slice(0,40);if(!ro||ro=='presentation'||ro=='none')return;
    \\if(t=='IFRAME'){let same=false;try{same=!!el.contentDocument}catch(e){}if(same)return;ro='iframe'}
    \\const s=sec(el);
    \\let st=0;if(el===fe)st|=1;if(el.disabled||el.getAttribute('aria-disabled')=='true')st|=2;
    \\if(el.checked||el.getAttribute('aria-checked')=='true'||el.getAttribute('aria-pressed')=='true')st|=4;
    \\if(el.selected||el.getAttribute('aria-selected')=='true')st|=8;
    \\if(el.getAttribute('aria-expanded')=='true'||(t=='SUMMARY'&&el.parentElement&&el.parentElement.open))st|=16;
    \\if(el.isContentEditable||((t=='INPUT'||t=='TEXTAREA')&&!el.readOnly&&!el.disabled&&/^(textbox|searchbox|combobox|spinbutton)$/.test(ro)))st|=32;
    \\if(s)st|=128;
    \\let f=0;if(el.tabIndex>=0)f|=1;if(t=='SELECT')f|=2;if(el.isContentEditable)f|=4;
    \\ix.set(el,out.length);els.push(el);
    \\const q=v=>Math.round(v*10);out.push([par(el,ix),wf(ro),wf(name(el,ro,s)),wf(val(el,s)),st,q(x),q(y),q(r.width),q(r.height),f])}
    \\scan(document,0,0,0);
    \\const m=W[K+'M']||(W[K+'M']=new Map());m.set(gen,els);for(const k of m.keys()){if(m.size<=4)break;m.delete(k)}
    \\const R=Math.round;return {g:gen,vw,vh,dpr:R(devicePixelRatio*1000),sx:R(screenX),sy:R(screenY),ow:R(outerWidth),oh:R(outerHeight),url:wf(location.href.slice(0,512)),title:wf(document.title.slice(0,200)),vis:document.visibilityState,e:out}};
    \\W[K+'A']=(gen,i,kind,arg)=>{const m=W[K+'M'],els=m&&m.get(gen),el=els&&els[i];
    \\if(!el||!el.isConnected)return {err:'stale'};
    \\const q=v=>Math.round(v*10);
    \\const inn=(x,y)=>{for(let p=x;p;p=p.parentNode||p.host)if(p===y)return true;return false};
    \\const vis=e=>!e.checkVisibility||e.checkVisibility({checkVisibilityCSS:true,checkOpacity:true});
    \\const hit=(d,x,y,want)=>{let h=d.elementFromPoint(x,y);
    \\while(h&&h.shadowRoot){const k=h.shadowRoot.elementFromPoint(x,y);if(!k||k===h)break;h=k}return !!h&&inn(h,want)};
    \\const spot=(e,fx,fy)=>{const r=e.getBoundingClientRect();let x=r.left+r.width*fx,y=r.top+r.height*fy;
    \\if(!hit(e.ownerDocument,x,y,e))return null;let w=e.ownerDocument.defaultView;
    \\while(w&&w.frameElement){const f=w.frameElement,fr=f.getBoundingClientRect();x+=fr.left+f.clientLeft;y+=fr.top+f.clientTop;
    \\if(!vis(f)||!hit(f.ownerDocument,x,y,f))return null;w=w.parent}
    \\return {x:q(x),y:q(y),w:q(r.width),h:q(r.height)}};
    \\const aim=e=>{if(!vis(e))return null;const r=e.getBoundingClientRect();if(r.width<=0||r.height<=0)return null;
    \\for(const [a,b] of [[.5,.5],[.25,.25],[.75,.25],[.25,.75],[.75,.75]]){const c=spot(e,a,b);if(c)return c}return null};
    \\const deep=d=>{let a=d.activeElement;while(a&&a.shadowRoot&&a.shadowRoot.activeElement)a=a.shadowRoot.activeElement;return a};
    \\if(kind=='point'){const r0=el.getBoundingClientRect();if(r0.width<=0||r0.height<=0)return {err:'hidden'};
    \\let x=r0.left+r0.width/2,y=r0.top+r0.height/2,w=el.ownerDocument.defaultView;
    \\while(w&&w.frameElement){const f=w.frameElement,fr=f.getBoundingClientRect();x+=fr.left+f.clientLeft;y+=fr.top+f.clientTop;w=w.parent}
    \\if(x<0||y<0||x>=innerWidth||y>=innerHeight)el.scrollIntoView({block:'nearest',inline:'nearest'});
    \\const c=aim(el);if(c)return c;
    \\if(el.tagName=='INPUT')for(const l of el.labels||[]){const d=aim(l);if(d)return d}
    \\return {err:vis(el)?'covered':'hidden'}}
    \\if(kind=='focus'){el.focus();return {ok:1}}
    \\if(kind=='scroll'){el.scrollIntoView({block:'center',inline:'nearest'});return {ok:1}}
    \\if(kind=='select_all'){el.focus();if(el.tagName=='SELECT')return {select:1};
    \\const a=deep(el.ownerDocument),ed=x=>x.tagName=='INPUT'||x.tagName=='TEXTAREA'||x.isContentEditable;
    \\if(!a||!(a===el||(inn(a,el)&&ed(a))||(el.isContentEditable&&a.isContentEditable&&inn(el,a))))return {err:'focus'};
    \\for(let w=el.ownerDocument.defaultView;w&&w.frameElement;w=w.parent)if(deep(w.parent.document)!==w.frameElement)return {err:'focus'};
    \\const x=inn(a,el)?a:el;
    \\if(typeof x.select=='function')x.select();else{const s=x.ownerDocument.getSelection(),r=x.ownerDocument.createRange();r.selectNodeContents(x);s.removeAllRanges();s.addRange(r)}return {ok:1}}
    \\if(kind=='option'){const want=String(arg).trim().toLowerCase();
    \\for(const o of el.options||[]){if(o.text.trim().toLowerCase()==want||o.value.toLowerCase()==want){el.value=o.value;
    \\el.dispatchEvent(new Event('input',{bubbles:true}));el.dispatchEvent(new Event('change',{bubbles:true}));return {ok:1}}}return {err:'option'}}
    \\if(kind=='value'){if(sec(el))return {v:null};
    \\if(el.tagName=='SELECT'){const o=el.selectedOptions[0];return {v:o?wf(o.text.slice(0,4000)):''}}
    \\if('value' in el&&el.tagName!='BUTTON'&&el.tagName!='LI')return {v:wf(String(el.value).slice(0,4000))};
    \\return {v:wf((el.innerText||'').slice(0,4000))}}
    \\return {err:'kind'}};
    \\return 1})
;

/// One collected element, as the walker returns it.
pub const El = struct {
    parent: i32 = -1,
    role: []const u8 = "",
    name: []const u8 = "",
    value: []const u8 = "",
    states: dom.States = .{},
    /// CSS pixels relative to the top-level viewport.
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    focusable: bool = false,
    is_select: bool = false,
};

/// A read of one page.
pub const Page = struct {
    gen: u64 = 0,
    vw: f64 = 0,
    vh: f64 = 0,
    dpr: f64 = 1,
    sx: f64 = 0,
    sy: f64 = 0,
    ow: f64 = 0,
    oh: f64 = 0,
    url: []const u8 = "",
    title: []const u8 = "",
    visible: bool = true,
    els: []El = &.{},
};

fn num(v: ?std.json.Value) f64 {
    const x = v orelse return 0;
    return switch (x) {
        .integer => |i| @floatFromInt(i),
        .float => |f| if (std.math.isFinite(f)) f else 0,
        .number_string => |t| @floatFromInt(std.fmt.parseInt(i64, t, 10) catch 0),
        else => 0,
    };
}

fn str(v: ?std.json.Value) []const u8 {
    const x = v orelse return "";
    return if (x == .string) x.string else "";
}

/// Reads the walker's result (the `value` of a by-value evaluate). Strings
/// point into `v`; `els` is allocated with `a`. The walker sends whole
/// numbers only (rects in tenths of a CSS pixel, the pixel ratio in
/// thousandths), so no float parser is linked.
pub fn parsePage(a: std.mem.Allocator, v: std.json.Value) error{ OutOfMemory, BadPage }!Page {
    if (v != .object) return error.BadPage;
    const o = &v.object;
    var p: Page = .{
        .gen = @intFromFloat(@max(0, num(o.get("g")))),
        .vw = num(o.get("vw")),
        .vh = num(o.get("vh")),
        .dpr = num(o.get("dpr")) / 1000,
        .sx = num(o.get("sx")),
        .sy = num(o.get("sy")),
        .ow = num(o.get("ow")),
        .oh = num(o.get("oh")),
        .url = str(o.get("url")),
        .title = str(o.get("title")),
        .visible = !std.mem.eql(u8, str(o.get("vis")), "hidden"),
    };
    if (p.dpr <= 0) p.dpr = 1;
    const arr = o.get("e") orelse return error.BadPage;
    if (arr != .array) return error.BadPage;
    const els = try a.alloc(El, arr.array.items.len);
    var n: usize = 0;
    for (arr.array.items) |e| {
        if (e != .array or e.array.items.len < 10) continue;
        const f = e.array.items;
        const flags: u32 = @intFromFloat(std.math.clamp(num(f[9]), 0, 255));
        els[n] = .{
            .parent = @intFromFloat(std.math.clamp(num(f[0]), -1, 1 << 30)),
            .role = str(f[1]),
            .name = str(f[2]),
            .value = str(f[3]),
            .states = @bitCast(@as(u8, @intFromFloat(std.math.clamp(num(f[4]), 0, 255)))),
            .x = num(f[5]) / 10,
            .y = num(f[6]) / 10,
            .w = num(f[7]) / 10,
            .h = num(f[8]) / 10,
            .focusable = flags & 1 != 0,
            .is_select = flags & 2 != 0,
        };
        n += 1;
    }
    p.els = if (n == els.len) els else try a.realloc(els, n);
    return p;
}

/// A web role name (ARIA role, else the walker's tag-based role) as the
/// engine's role.
pub fn mapRole(r: []const u8) dom.Role {
    const table = [_]struct { []const u8, dom.Role }{
        .{ "link", .link },               .{ "button", .button },       .{ "textbox", .textbox },
        .{ "searchbox", .textbox },       .{ "checkbox", .checkbox },   .{ "menuitemcheckbox", .checkbox },
        .{ "radio", .radio },             .{ "menuitemradio", .radio }, .{ "switch", .switch_ },
        .{ "combobox", .combobox },       .{ "listbox", .list },        .{ "option", .listitem },
        .{ "listitem", .listitem },       .{ "list", .list },           .{ "menuitem", .menuitem },
        .{ "menu", .menu },               .{ "menubar", .menubar },     .{ "tab", .tab },
        .{ "tablist", .tablist },         .{ "heading", .heading },     .{ "img", .image },
        .{ "image", .image },             .{ "slider", .slider },       .{ "spinbutton", .spinbutton },
        .{ "dialog", .dialog },           .{ "alertdialog", .dialog },  .{ "table", .table },
        .{ "grid", .table },              .{ "treegrid", .table },      .{ "row", .row },
        .{ "cell", .cell },               .{ "gridcell", .cell },       .{ "columnheader", .cell },
        .{ "rowheader", .cell },          .{ "tree", .tree },           .{ "treeitem", .treeitem },
        .{ "progressbar", .progressbar }, .{ "scrollbar", .scrollbar }, .{ "toolbar", .toolbar },
        .{ "group", .group },             .{ "radiogroup", .group },    .{ "label", .text },
        .{ "status", .text },             .{ "alert", .text },          .{ "note", .text },
        .{ "tooltip", .text },            .{ "text", .text },           .{ "paragraph", .text },
        .{ "document", .document },
    };
    for (table) |e| if (std.ascii.eqlIgnoreCase(e[0], r)) return e[1];
    return .other;
}

/// What the bridge can do to an element of this role.
pub fn actionsFor(role: dom.Role, el: *const El) dom.Actions {
    if (el.states.disabled) return .{};
    return switch (role) {
        .link, .button, .menuitem, .tab, .listitem, .treeitem => .{ .press = true, .focus = el.focusable },
        .checkbox, .radio, .switch_ => .{ .press = true, .toggle = true, .focus = true },
        .textbox, .spinbutton, .slider => if (el.states.editable or role != .textbox) .{ .set_value = true, .focus = true } else .{},
        // A select, or a text field with a list; a custom combobox that
        // cannot take text is only pressed.
        .combobox => .{ .press = true, .set_value = el.states.editable or el.is_select, .focus = true },
        .other, .image, .cell, .row => if (el.focusable) .{ .press = true, .focus = true } else .{},
        else => .{},
    };
}

/// Maps CSS pixels to the engine's screen coordinates.
pub const Mapping = struct {
    ox: f64,
    oy: f64,
    scale: f64,
    /// True when derived from the OS web area's bounds (exact); false when
    /// estimated from the window metrics the page reports.
    exact: bool,

    pub fn rect(m: Mapping, x: f64, y: f64, w: f64, h: f64) dom.Rect {
        return .{ .x = clampI(m.ox + x * m.scale), .y = clampI(m.oy + y * m.scale), .w = clampI(w * m.scale), .h = clampI(h * m.scale) };
    }

    fn clampI(v: f64) i32 {
        if (!std.math.isFinite(v)) return 0;
        return @intFromFloat(std.math.clamp(@round(v), -1e9, 1e9));
    }
};

/// The OS web area's bounds give an exact mapping (zoom, HiDPI and macOS
/// points included). Without one, the page's own window metrics give an
/// estimate: `screenX/Y` plus the browser frame, times the device pixel
/// ratio where the engine works in device pixels (`points` false).
pub fn mapping(p: *const Page, webarea: ?dom.Rect, points: bool) Mapping {
    if (webarea) |r| if (!r.isEmpty() and p.vw > 0) {
        return .{ .ox = @floatFromInt(r.x), .oy = @floatFromInt(r.y), .scale = @as(f64, @floatFromInt(r.w)) / p.vw, .exact = true };
    };
    const s: f64 = if (points) 1 else p.dpr;
    const frame_x = @max(0, (p.ow - p.vw) / 2);
    const frame_y = @max(0, p.oh - p.vh);
    return .{ .ox = (p.sx + frame_x) * s, .oy = (p.sy + frame_y) * s, .scale = s, .exact = false };
}

/// Web handles: bit 63 set, then a 43-bit read generation and a 20-bit
/// element index. OS handles are pointers or small ids, which never set
/// bit 63 in user space.
pub const handle_tag: u64 = 1 << 63;

pub fn webHandle(gen: u64, index: usize) usize {
    comptime std.debug.assert(@sizeOf(usize) == 8);
    return @intCast(handle_tag | ((gen & ((1 << 43) - 1)) << 20) | (@as(u64, index) & 0xfffff));
}

pub fn isWebHandle(h: usize) bool {
    return @sizeOf(usize) == 8 and @as(u64, h) & handle_tag != 0;
}

pub fn handleGen(h: usize) u64 {
    return (@as(u64, h) >> 20) & ((1 << 43) - 1);
}

pub fn handleIndex(h: usize) u32 {
    return @intCast(@as(u64, h) & 0xfffff);
}

/// Appends the page's elements under node `parent` (source `.web`).
/// Returns the number added; stops quietly when the builder is full.
pub fn append(b: *dom.Builder, p: *const Page, parent: u32, map: Mapping) dom.Builder.AddError!usize {
    const gpa = b.snap.allocator();
    const at = try gpa.alloc(u32, p.els.len);
    @memset(at, std.math.maxInt(u32));
    var added: usize = 0;
    for (p.els, 0..) |*e, i| {
        const role = if (std.mem.eql(u8, e.role, "iframe")) dom.Role.other else mapRole(e.role);
        const up: u32 = if (e.parent >= 0 and @as(usize, @intCast(e.parent)) < i and at[@intCast(e.parent)] != std.math.maxInt(u32)) at[@intCast(e.parent)] else parent;
        const depth = b.snap.nodes.items[up].depth +| 1;
        const idx = b.add(.{
            .parent = up,
            .depth = depth,
            .role = role,
            .raw_role = if (role == .other) e.role else "",
            .name = e.name,
            .value = if (e.states.password) "" else e.value,
            .bounds = map.rect(e.x, e.y, e.w, e.h),
            .actions = actionsFor(role, e),
            .states = e.states,
            .handle = webHandle(p.gen, i),
            .source = .web,
        }) catch |err| switch (err) {
            error.Full => {
                b.snap.complete = false;
                return added;
            },
            else => |x| return x,
        };
        at[i] = idx;
        added += 1;
    }
    return added;
}

// ---- tests ----

const testing = std.testing;

test "role mapping" {
    try testing.expectEqual(dom.Role.button, mapRole("button"));
    try testing.expectEqual(dom.Role.link, mapRole("LINK"));
    try testing.expectEqual(dom.Role.switch_, mapRole("switch"));
    try testing.expectEqual(dom.Role.textbox, mapRole("searchbox"));
    try testing.expectEqual(dom.Role.listitem, mapRole("option"));
    try testing.expectEqual(dom.Role.image, mapRole("img"));
    try testing.expectEqual(dom.Role.heading, mapRole("heading"));
    try testing.expectEqual(dom.Role.text, mapRole("status"));
    try testing.expectEqual(dom.Role.other, mapRole("nav"));
    const dis: El = .{ .states = .{ .disabled = true } };
    try testing.expect(!actionsFor(.button, &dis).any());
    const box: El = .{ .states = .{ .editable = true } };
    try testing.expect(actionsFor(.textbox, &box).set_value);
    const ro: El = .{};
    try testing.expect(!actionsFor(.textbox, &ro).any());
}

test "a combobox takes a value only when it is a select or a text field" {
    const sel: El = .{ .is_select = true };
    try testing.expect(actionsFor(.combobox, &sel).set_value);
    const field: El = .{ .states = .{ .editable = true } };
    try testing.expect(actionsFor(.combobox, &field).set_value);
    // A div with role=combobox: pressing opens it; typing would go nowhere.
    const custom: El = .{ .focusable = true };
    const a = actionsFor(.combobox, &custom);
    try testing.expect(a.press and !a.set_value);
}

test "walker source: one function of the name prefix, no fixed global names" {
    try testing.expect(std.mem.startsWith(u8, define_js, "((K)=>{"));
    try testing.expect(std.mem.endsWith(u8, define_js, "return 1})"));
    try testing.expect(std.mem.indexOf(u8, define_js, "__vouy") == null);
    try testing.expect(std.mem.indexOf(u8, define_js, "W[K+'W']=") != null);
    try testing.expect(std.mem.indexOf(u8, define_js, "W[K+'A']=") != null);
    try testing.expect(std.mem.indexOf(u8, define_js, "checkOpacity:true") != null);
}

test "handles: tag, generation and index survive the round trip" {
    const h = webHandle(123456, 789);
    try testing.expect(isWebHandle(h));
    try testing.expectEqual(@as(u64, 123456), handleGen(h));
    try testing.expectEqual(@as(u32, 789), handleIndex(h));
    try testing.expect(!isWebHandle(0x7fff_1234_5678));
}

test "walker JSON to nodes, with exact and estimated mappings" {
    const gpa = testing.allocator;
    const json =
        \\{"g":7,"vw":800,"vh":600,"dpr":2000,"sx":10,"sy":20,"ow":800,"oh":680,"url":"file:///t.html","title":"T","vis":"visible",
        \\"e":[[-1,"form","Order","",0,0,0,8000,6000,0],
        \\[0,"textbox","Title","Invoice",33,100,200,2000,300,1],
        \\[0,"textbox","Password","",160,100,600,2000,300,1],
        \\[0,"button","Export PDF","",0,100,1000,1000,300,1],
        \\[0,"checkbox","Remember","",4,100,1400,200,200,1],
        \\[9,"combobox","Size","Two",0,100,1800,800,200,3],
        \\"junk"]}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, json, .{ .parse_numbers = false });
    defer parsed.deinit();
    const page = try parsePage(gpa, parsed.value);
    defer gpa.free(page.els);
    try testing.expectEqual(@as(u64, 7), page.gen);
    try testing.expectEqual(@as(usize, 6), page.els.len);
    try testing.expect(page.els[1].states.focused and page.els[1].states.editable);
    try testing.expect(page.els[2].states.password);
    try testing.expect(page.els[4].states.checked);
    try testing.expect(page.els[5].is_select);

    // Exact: the OS web area is at (100, 200) and 1600 px wide (HiDPI).
    const exact = mapping(&page, .{ .x = 100, .y = 200, .w = 1600, .h = 1200 }, false);
    try testing.expect(exact.exact);
    const r = exact.rect(10, 20, 200, 30);
    try testing.expectEqual(dom.Rect{ .x = 120, .y = 240, .w = 400, .h = 60 }, r);
    // Estimated: (screenX + 0) * dpr, (screenY + 80 px of toolbar) * dpr.
    const est = mapping(&page, null, false);
    try testing.expectEqual(dom.Rect{ .x = 40, .y = 240, .w = 400, .h = 60 }, est.rect(10, 20, 200, 30));

    var snap = dom.Snapshot.init(gpa);
    defer snap.deinit();
    var b: dom.Builder = .{ .snap = &snap, .max_nodes = 100 };
    const win = try b.add(.{ .role = .window, .name = "T - Chromium" });
    const area = try b.add(.{ .role = .webarea, .parent = win, .depth = 1 });
    try testing.expectEqual(@as(usize, 6), try append(&b, &page, area, exact));
    const nodes = snap.nodes.items;
    try testing.expectEqual(@as(usize, 8), nodes.len);
    try testing.expectEqual(dom.Role.other, nodes[2].role);
    try testing.expectEqualStrings("form", nodes[2].raw_role);
    try testing.expectEqual(@as(?u32, 2), nodes[3].parent);
    try testing.expectEqual(@as(u8, 3), nodes[3].depth);
    try testing.expectEqualStrings("Invoice", nodes[3].value);
    try testing.expectEqual(dom.Node.Source.web, nodes[5].source);
    try testing.expect(nodes[5].actions.press);
    try testing.expectEqual(@as(u32, 3), handleIndex(nodes[5].handle));
    try testing.expectEqual(@as(u64, 7), handleGen(nodes[5].handle));
    // An out-of-order parent index falls back to the graft point.
    try testing.expectEqual(@as(?u32, area), nodes[7].parent);
    try testing.expect(nodes[7].actions.set_value);
    try snap.finish(gpa, null);
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    _ = try dom.render(&text.writer, &snap, null);
    try testing.expect(std.mem.indexOf(u8, text.written(), "button \"Export PDF\"") != null);
}
