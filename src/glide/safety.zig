//! Safety rules that hold before anything leaves the engine:
//!
//! - Sensitive apps (password managers, keychains, system authentication
//!   dialogs and apps the user lists in `mask_apps`) are masked whole.
//! - Password fields never carry their value.
//! - Destructive actions (send, delete, pay, ...) are classified so the
//!   caller can ask for confirmation first.
//! - On-screen text is untrusted. `writeUntrusted` escapes it so a window
//!   title or button name cannot start a new line and forge a header or an
//!   element line in the compact text form.

const std = @import("std");
const dom = @import("dom.zig");

/// App names (case-insensitive substrings) that are always masked.
const sensitive_apps = [_][]const u8{
    "1password",        "bitwarden",          "keepass",            "lastpass",
    "dashlane",         "keychain access",    "proton pass",        "enpass",
    "nordpass",         "roboform",           "keeper password",    "authy",
    "authenticator",    "polkit",             "pinentry",           "ssh-askpass",
    "gcr-prompter",     "seahorse",           "kwallet",            "securityagent",
    "windows security", "credentialuibroker", "credential manager", "consent.exe",
    "coreauth",         "logonui",
};

/// App names that are masked only on a whole-name match (too generic as substrings).
const sensitive_exact = [_][]const u8{ "passwords", "keeper" };

/// Window titles of system authentication dialogs (case-insensitive substrings).
const sensitive_windows = [_][]const u8{ "authentication required", "windows security", "user account control" };

/// True when the app or window must be masked. `extra` is the user's `mask_apps`
/// list, matched as case-insensitive substrings of the app name.
pub fn isSensitiveApp(app: []const u8, window: []const u8, extra: []const []const u8) bool {
    const a = std.mem.trim(u8, app, " ");
    for (sensitive_apps) |s| if (containsIgnoreCase(a, s)) return true;
    for (sensitive_exact) |s| if (std.ascii.eqlIgnoreCase(a, s)) return true;
    for (sensitive_windows) |s| if (containsIgnoreCase(window, s)) return true;
    for (extra) |s| if (s.len > 0 and containsIgnoreCase(a, s)) return true;
    return false;
}

/// Blanks the value of every password field so it never reaches the text form,
/// a diff, `find` or a log.
pub fn maskPasswords(s: *dom.Snapshot) void {
    for (s.nodes.items) |*n| if (n.states.password) {
        n.value = "";
    };
}

pub const Kind = enum {
    send,
    delete,
    pay,
    submit,
    transfer,
    erase,
    shutdown,
    signout,

    /// Completes "\"Send\" <what>. Confirm to continue."
    pub fn describe(k: Kind) []const u8 {
        return switch (k) {
            .send => "sends a message",
            .delete => "deletes something",
            .pay => "spends money",
            .submit => "places an order",
            .transfer => "transfers money or data",
            .erase => "erases data",
            .shutdown => "shuts down or restarts the computer",
            .signout => "signs you out",
        };
    }
};

const Rule = struct { words: []const u8, kind: ?Kind };

/// Whole-word phrases. A `null` kind is an exception checked first, so
/// "Send to Back" in a drawing app is not a message being sent. Bare "format"
/// is not destructive (it is a menu in every editor); "format disk" is.
const rules = [_]Rule{
    .{ .words = "send to back", .kind = null },     .{ .words = "send backward", .kind = null },
    .{ .words = "send backwards", .kind = null },   .{ .words = "send to front", .kind = null },
    .{ .words = "send", .kind = .send },            .{ .words = "resend", .kind = .send },
    .{ .words = "delete", .kind = .delete },        .{ .words = "remove", .kind = .delete },
    .{ .words = "discard", .kind = .delete },       .{ .words = "uninstall", .kind = .delete },
    .{ .words = "move to trash", .kind = .delete }, .{ .words = "empty trash", .kind = .delete },
    .{ .words = "move to bin", .kind = .delete },   .{ .words = "empty bin", .kind = .delete },
    .{ .words = "pay", .kind = .pay },              .{ .words = "buy", .kind = .pay },
    .{ .words = "purchase", .kind = .pay },         .{ .words = "submit payment", .kind = .pay },
    .{ .words = "submit order", .kind = .submit },  .{ .words = "place order", .kind = .submit },
    .{ .words = "confirm order", .kind = .submit }, .{ .words = "complete order", .kind = .submit },
    .{ .words = "transfer", .kind = .transfer },    .{ .words = "erase", .kind = .erase },
    .{ .words = "wipe", .kind = .erase },           .{ .words = "factory reset", .kind = .erase },
    .{ .words = "format disk", .kind = .erase },    .{ .words = "format drive", .kind = .erase },
    .{ .words = "format volume", .kind = .erase },  .{ .words = "format partition", .kind = .erase },
    .{ .words = "shut down", .kind = .shutdown },   .{ .words = "shutdown", .kind = .shutdown },
    .{ .words = "power off", .kind = .shutdown },   .{ .words = "restart", .kind = .shutdown },
    .{ .words = "reboot", .kind = .shutdown },      .{ .words = "sign out", .kind = .signout },
    .{ .words = "signout", .kind = .signout },      .{ .words = "log out", .kind = .signout },
    .{ .words = "logout", .kind = .signout },       .{ .words = "log off", .kind = .signout },
    .{ .words = "sign off", .kind = .signout },
};

/// Classifies an element name or label. Matching is by whole words, so
/// "Sender", "Sent" and "Deleted Items" are not destructive. Exceptions are
/// blanked out first, so they hide only their own words: "Delete (Send to
/// Back)" is still a delete.
pub fn classify(text: []const u8) ?Kind {
    var buf: [512]u8 = undefined;
    const words = wordsLower(text, &buf);
    for (rules) |r| if (r.kind == null) {
        while (findPhrase(words, r.words)) |at| @memset(words[at..][0..r.words.len], ' ');
    };
    for (rules) |r| if (r.kind != null and findPhrase(words, r.words) != null) return r.kind;
    return null;
}

/// Classifies text about to be typed. Only short text counts (confirmation
/// boxes such as "type DELETE to confirm"); typing a sentence that mentions
/// "send" sends nothing.
pub fn classifyTyped(text: []const u8) ?Kind {
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    var n: usize = 0;
    while (it.next()) |_| n += 1;
    if (n == 0 or n > 3) return null;
    return classify(text);
}

/// Lowercases `text` into `buf` with every run of bytes that are not ASCII
/// letters or digits turned into one space ("Erase…" is the word "erase"),
/// and a leading and trailing space so phrases match on word boundaries with
/// a plain substring search.
fn wordsLower(text: []const u8, buf: []u8) []u8 {
    var n: usize = 0;
    buf[n] = ' ';
    n += 1;
    for (text) |c| {
        if (n + 2 >= buf.len) break;
        if (std.ascii.isAlphanumeric(c)) {
            buf[n] = std.ascii.toLower(c);
            n += 1;
        } else if (buf[n - 1] != ' ') {
            buf[n] = ' ';
            n += 1;
        }
    }
    if (buf[n - 1] != ' ') {
        buf[n] = ' ';
        n += 1;
    }
    return buf[0..n];
}

/// Where `phrase` starts in `words` as whole words, or null.
fn findPhrase(words: []const u8, phrase: []const u8) ?usize {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, words, i, phrase)) |at| : (i = at + 1) {
        if (at > 0 and words[at - 1] == ' ' and at + phrase.len < words.len and words[at + phrase.len] == ' ') return at;
    }
    return null;
}

/// Case-insensitive (ASCII) substring test.
pub fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i..][0..needle.len], needle)) return true;
    }
    return false;
}

/// Writes on-screen text so it stays on one line and inside its quotes:
/// `\` and `"` are escaped, newlines and tabs become `\n`, `\r`, `\t`, other
/// control characters and the Unicode line breaks (U+0085, U+2028, U+2029)
/// become `\u` escapes. Invalid UTF-8 is replaced with U+FFFD.
pub fn writeUntrusted(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c < 0x80) {
            switch (c) {
                '"' => try w.writeAll("\\\""),
                '\\' => try w.writeAll("\\\\"),
                '\n' => try w.writeAll("\\n"),
                '\r' => try w.writeAll("\\r"),
                '\t' => try w.writeAll("\\t"),
                0...8, 11, 12, 14...0x1f, 0x7f => try w.print("\\u{x:0>4}", .{c}),
                else => try w.writeByte(c),
            }
            i += 1;
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(c) catch 0;
        if (len == 0 or i + len > s.len) {
            try w.writeAll("\u{FFFD}");
            i += 1;
            continue;
        }
        const cp = std.unicode.utf8Decode(s[i..][0..len]) catch {
            try w.writeAll("\u{FFFD}");
            i += 1;
            continue;
        };
        switch (cp) {
            0x85, 0x2028, 0x2029 => try w.print("\\u{x:0>4}", .{cp}),
            else => try w.writeAll(s[i..][0..len]),
        }
        i += len;
    }
}

test "sensitive apps" {
    try std.testing.expect(isSensitiveApp("1Password 8", "", &.{}));
    try std.testing.expect(isSensitiveApp("KeePassXC", "db.kdbx", &.{}));
    try std.testing.expect(isSensitiveApp("Bitwarden", "", &.{}));
    try std.testing.expect(isSensitiveApp("Keychain Access", "", &.{}));
    try std.testing.expect(isSensitiveApp("Passwords", "", &.{}));
    try std.testing.expect(isSensitiveApp("polkit-gnome-authentication-agent-1", "", &.{}));
    try std.testing.expect(isSensitiveApp("gnome-shell", "Authentication Required", &.{}));
    try std.testing.expect(isSensitiveApp("CredentialUIBroker.exe", "", &.{}));
    try std.testing.expect(isSensitiveApp("explorer", "Windows Security", &.{}));
    try std.testing.expect(isSensitiveApp("coreautha", "", &.{}));
    try std.testing.expect(isSensitiveApp("Signal", "Chats", &.{"signal"}));
    try std.testing.expect(!isSensitiveApp("Firefox", "Passwords - Mozilla Firefox", &.{}));
    try std.testing.expect(!isSensitiveApp("Safari", "Login", &.{ "", "Signal" }));
    try std.testing.expect(!isSensitiveApp("Notes", "", &.{}));
}

test "destructive classification" {
    const t = std.testing;
    try t.expectEqual(Kind.send, classify("Send").?);
    try t.expectEqual(Kind.send, classify("Send now ⌘↵").?);
    try t.expectEqual(Kind.delete, classify("Delete").?);
    try t.expectEqual(Kind.delete, classify("Move to Trash").?);
    try t.expectEqual(Kind.pay, classify("Buy now").?);
    try t.expectEqual(Kind.pay, classify("Pay $12.00").?);
    try t.expectEqual(Kind.submit, classify("Submit order").?);
    try t.expectEqual(Kind.transfer, classify("Transfer funds").?);
    try t.expectEqual(Kind.erase, classify("Erase…").?);
    try t.expectEqual(Kind.erase, classify("Format disk").?);
    try t.expectEqual(Kind.shutdown, classify("Shut Down…").?);
    try t.expectEqual(Kind.signout, classify("Log out").?);
    try t.expectEqual(Kind.signout, classify("sign-out").?);
    // Whole words only, and known exceptions.
    try t.expect(classify("Sender") == null);
    try t.expect(classify("Sent") == null);
    try t.expect(classify("Deleted Items") == null);
    try t.expect(classify("PayPal balance") == null);
    try t.expect(classify("Send to Back") == null);
    // An exception hides only its own words.
    try t.expectEqual(Kind.delete, classify("Delete all files (Send to Back)").?);
    try t.expectEqual(Kind.send, classify("Send to Back, then Send").?);
    try t.expect(classify("Empty / send to back / trash") == null);
    try t.expect(classify("Format") == null);
    try t.expect(classify("Submit") == null);
    try t.expect(classify("Export PDF") == null);
    try t.expect(classify("") == null);
    // Typed text counts only when short.
    try t.expectEqual(Kind.delete, classifyTyped("DELETE").?);
    try t.expect(classifyTyped("I will send the report tomorrow") == null);
}

test "untrusted text cannot break a line" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeUntrusted(&w, "a\"b\\c\nAPP: x\r\t\x01\u{2028}z\xff");
    try std.testing.expectEqualStrings("a\\\"b\\\\c\\nAPP: x\\r\\t\\u0001\\u2028z\u{FFFD}", w.buffered());
    try std.testing.expect(std.mem.indexOfScalar(u8, w.buffered(), '\n') == null);
}

test "password values are masked" {
    var s = dom.Snapshot.init(std.testing.allocator);
    defer s.deinit();
    var b: dom.Builder = .{ .snap = &s, .max_nodes = 10 };
    _ = try b.add(.{ .role = .textbox, .name = "Password", .value = "hunter2", .states = .{ .password = true } });
    _ = try b.add(.{ .role = .textbox, .name = "User", .value = "sam" });
    maskPasswords(&s);
    try std.testing.expectEqualStrings("", s.nodes.items[0].value);
    try std.testing.expectEqualStrings("sam", s.nodes.items[1].value);
}
