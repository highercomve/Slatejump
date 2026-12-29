const std = @import("std");

pub const max_input = 256;
const spaces = " \t\r\n";

pub fn evaluate(input: []const u8) ?f64 {
    if (input.len > max_input) return null;
    const trimmed = std.mem.trim(u8, input, spaces);
    const explicit = std.mem.startsWith(u8, trimmed, "=");
    const expression = if (explicit) trimmed[1..] else trimmed;
    if (std.ascii.findIgnoreCase(expression, "% off ")) |index| {
        const rate = arithmetic(expression[0..index]) orelse return null;
        const total = arithmetic(expression[index + "% off ".len ..]) orelse return null;
        const result = total * (1 - rate / 100);
        return if (std.math.isFinite(result)) result else null;
    }
    if (!explicit and std.mem.indexOfAny(u8, expression, "+-*/()%") == null) return null;
    return arithmetic(expression);
}

const Stack = struct {
    values: [max_input]f64 = undefined,
    operators: [max_input]u8 = undefined,
    value_count: usize = 0,
    operator_count: usize = 0,

    fn reduce(self: *Stack) bool {
        std.debug.assert(self.operator_count > 0);
        const op = self.operators[self.operator_count - 1];
        self.operator_count -= 1;
        if (self.value_count == 0) return false;
        const right = &self.values[self.value_count - 1];
        if (op == '~' or op == '#') {
            if (op == '~') right.* = -right.*;
            return true;
        }
        if (self.value_count < 2) return false;
        const left = &self.values[self.value_count - 2];
        left.* = switch (op) {
            '+' => left.* + right.*,
            '-' => left.* - right.*,
            '*' => left.* * right.*,
            '/' => if (right.* != 0) left.* / right.* else return false,
            else => return false,
        };
        self.value_count -= 1;
        return std.math.isFinite(left.*);
    }

    fn top(self: *const Stack) ?u8 {
        if (self.operator_count == 0) return null;
        return self.operators[self.operator_count - 1];
    }

    fn push(self: *Stack, op: u8) void {
        std.debug.assert(self.operator_count < self.operators.len);
        self.operators[self.operator_count] = op;
        self.operator_count += 1;
    }

    fn accept_operator(self: *Stack, ch: u8) ?Expected {
        switch (ch) {
            ')' => {
                while (self.top()) |top_op| {
                    if (top_op == '(') {
                        self.operator_count -= 1;
                        return .operator;
                    }
                    if (!self.reduce()) return null;
                }
                return null;
            },
            '%' => self.values[self.value_count - 1] /= 100,
            '+', '-', '*', '/' => {
                while (self.top()) |top_op| {
                    if (precedence(top_op) < precedence(ch)) break;
                    if (!self.reduce()) return null;
                }
                self.push(ch);
                return .operand;
            },
            else => return null,
        }
        return .operator;
    }
};

const Expected = enum { operand, operator };

fn precedence(op: u8) u8 {
    return switch (op) {
        '~', '#' => 3,
        '*', '/' => 2,
        '+', '-' => 1,
        else => 0,
    };
}

fn arithmetic(expression: []const u8) ?f64 {
    std.debug.assert(expression.len <= max_input);
    var stack: Stack = .{};
    var position: usize = 0;
    var expected: Expected = .operand;
    while (position < expression.len) : (position += 1) {
        const ch = expression[position];
        if (std.ascii.isWhitespace(ch)) continue;
        if (expected == .operand) {
            switch (ch) {
                '(' => stack.push(ch),
                '+', '-' => stack.push(if (ch == '-') '~' else '#'),
                '0'...'9', '.' => {
                    const end = number_end(expression, position);
                    const value = std.fmt.parseFloat(f64, expression[position..end]) catch return null;
                    if (!std.math.isFinite(value)) return null;
                    stack.values[stack.value_count] = value;
                    stack.value_count += 1;
                    position = end - 1;
                    expected = .operator;
                },
                else => return null,
            }
            continue;
        }
        expected = stack.accept_operator(ch) orelse return null;
    }
    if (expected == .operand) return null;
    while (stack.operator_count != 0) {
        if (!stack.reduce()) return null;
    }
    return if (stack.value_count == 1) stack.values[0] else null;
}

fn number_end(expression: []const u8, start: usize) usize {
    var end = start + 1;
    while (end < expression.len and (std.ascii.isDigit(expression[end]) or expression[end] == '.')) : (end += 1) {}
    return end;
}

test "precedence, percentages and unary signs" {
    try std.testing.expectEqual(@as(?f64, 14), evaluate("2 + 3 * 4"));
    try std.testing.expectEqual(@as(?f64, -20), evaluate("-(2 + 3) * 4"));
    try std.testing.expectEqual(@as(?f64, 120), evaluate("20% off 150"));
    try std.testing.expectEqual(@as(?f64, 50), evaluate("25% * 200"));
    try std.testing.expectEqual(@as(?f64, 3.5), evaluate("=3.5"));
}

test "invalid input and division by zero" {
    for ([_][]const u8{ "", "calculator", "1 / 0", "3 +", "(1 + 2", "2 + 3)", "1 2", "20% off " }) |input| {
        try std.testing.expectEqual(@as(?f64, null), evaluate(input));
    }
}
