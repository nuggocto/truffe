//! TS 38.212 polar code specialized to the PBCH (K=56, N=512, E=864).
const std = @import("std");

pub const Payload = [32]u1;
pub const Word = [56]u1;
const n = 512;
pub const e = 864;
const list_size = 8;

// The fixed PBCH lengths select these entries from tables 5.3.1.1-1 and 5.3.1.2-1.
const pi = [56]u8{
    0,  2, 3,  5,  7,  10, 11, 12, 14, 15, 18, 19, 21, 24, 26, 30, 31, 32, 1,  4,  6,  8,  13, 16, 20, 22, 25, 27,
    33, 9, 17, 23, 28, 34, 29, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55,
};
const information = [56]u16{
    247, 253, 254, 255, 367, 375, 379, 381, 382, 383, 415, 431, 439, 441, 443, 444, 445, 446, 447, 463,
    469, 470, 471, 473, 474, 475, 476, 477, 478, 479, 483, 485, 486, 487, 489, 490, 491, 492, 493, 494,
    495, 497, 498, 499, 500, 501, 502, 503, 504, 505, 506, 507, 508, 509, 510, 511,
};

fn rateIndex(i: usize) usize {
    const p = [32]usize{ 0, 1, 2, 4, 3, 5, 6, 7, 8, 16, 9, 17, 10, 18, 11, 19, 12, 20, 13, 21, 14, 22, 15, 23, 24, 25, 26, 28, 27, 29, 30, 31 };
    return p[(i % n) / 16] * 16 + i % 16;
}

pub fn crc24c(bits: []const u1) u24 {
    var crc: u24 = 0;
    for (bits) |bit| {
        const feedback = (crc >> 23) ^ bit;
        crc <<= 1;
        if (feedback != 0) crc ^= 0xb2b117;
    }
    return crc;
}

pub fn withCrc(payload: Payload) Word {
    const crc = crc24c(&payload);
    var word: Word = undefined;
    word[0..32].* = payload;
    for (word[32..], 0..) |*bit, i| bit.* = @truncate(crc >> @intCast(23 - i));
    return word;
}

pub fn encode(payload: Payload) [e]u1 {
    const word = withCrc(payload);
    var d: [n]u1 = @splat(0);
    for (information, pi) |pos, i| d[pos] = word[i];

    var step: usize = 1;
    while (step < n) : (step *= 2) {
        var start: usize = 0;
        while (start < n) : (start += step * 2) {
            for (0..step) |i| d[start + i] ^= d[start + step + i];
        }
    }

    var bits: [e]u1 = undefined;
    for (&bits, 0..) |*bit, i| bit.* = d[rateIndex(i)];
    return bits;
}

const Path = struct {
    // At each depth only the current node's LLRs survive. Siblings reuse the same slice.
    llr: [2 * n]f64,
    partial: [n]u1,
    word: Word,
    metric: f64,
};

const Branch = struct {
    parent: usize,
    bit: u1,
    metric: f64,

    fn cheaper(_: void, a: Branch, b: Branch) bool {
        return a.metric < b.metric;
    }
};

pub const Decoder = struct {
    paths: [2][list_size]Path,
    bank: u1,
    count: usize,
    next_info: usize,

    fn active(self: *Decoder) []Path {
        return self.paths[self.bank][0..self.count];
    }

    fn split(self: *Decoder, pos: usize) void {
        var branches: [2 * list_size]Branch = undefined;
        for (self.active(), 0..) |*path, i| {
            const llr = path.llr[1];
            branches[2 * i] = .{ .parent = i, .bit = 0, .metric = path.metric + @max(0, -llr) };
            branches[2 * i + 1] = .{ .parent = i, .bit = 1, .metric = path.metric + @max(0, llr) };
        }
        const total = 2 * self.count;
        std.mem.sort(Branch, branches[0..total], {}, Branch.cheaper);

        // A parent can win twice. Preserve the old list until all survivors have copied it.
        self.count = @min(total, list_size);
        const next = self.bank ^ 1;
        for (branches[0..self.count], 0..) |branch, i| {
            const path = &self.paths[next][i];
            path.* = self.paths[self.bank][branch.parent];
            path.metric = branch.metric;
            path.partial[pos] = branch.bit;
            path.word[pi[self.next_info]] = branch.bit;
        }
        self.bank = next;
        self.next_info += 1;
    }

    fn visit(self: *Decoder, start: usize, len: usize) void {
        // A frozen subtree has a single all-zero codeword. Its min-sum penalty is additive.
        if (start + len <= information[self.next_info]) {
            for (self.active()) |*path| {
                for (path.llr[len..][0..len]) |x| path.metric += @max(0, -x);
                @memset(path.partial[start..][0..len], 0);
            }
            return;
        }
        if (len == 1) return self.split(start);

        const half = len / 2;
        for (self.active()) |*path| {
            for (0..half) |i| {
                const a = path.llr[len + i];
                const b = path.llr[len + half + i];
                const mag = @min(@abs(a), @abs(b));
                path.llr[half + i] = if ((a < 0) != (b < 0)) -mag else mag;
            }
        }
        self.visit(start, half);

        for (self.active()) |*path| {
            for (0..half) |i| {
                const a = path.llr[len + i];
                const b = path.llr[len + half + i];
                path.llr[half + i] = if (path.partial[start + i] == 0) b + a else b - a;
            }
        }
        self.visit(start + half, half);

        for (self.active()) |*path| {
            for (0..half) |i| path.partial[start + i] ^= path.partial[start + half + i];
        }
    }

    pub fn decode(self: *Decoder, llrs: *const [e]f64) ?Payload {
        self.bank = 0;
        self.count = 1;
        self.next_info = 0;
        const root = &self.paths[0][0];
        root.metric = 0;
        @memset(root.llr[n..], 0);
        for (llrs, 0..) |x, i| root.llr[n + rateIndex(i)] += x;
        self.visit(0, n);

        // Bit 511 is an information bit, so the final split leaves the list in metric order.
        for (self.active()) |*path| {
            if (crc24c(&path.word) == 0) return path.word[0..32].*;
        }
        return null;
    }
};
