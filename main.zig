const std = @import("std");
const Io = std.Io;
const Writer = Io.Writer;
const http = std.http;
const HostName = Io.net.HostName;
const json = std.json;
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const File = Io.File;
const Thread = std.Thread;

const api_base = "https://pokeapi.co/api/v2/";
const pokemon_species = "pokemon-species/";
const pokemon_form = "pokemon-form/";
const english = "en";
const retry_limit = 3;

pub const Species = struct {
    varieties: []SpeciesVariety,
    names: []const NameEntry,
};

pub const SpeciesVariety = struct {
    pokemon: Result,
};

pub const Pokemon = struct {
    id: u32,
    forms: []Result,
};

pub const Form = struct {
    names: []const NameEntry,
    is_default: bool,
    form_name: []const u8,
    sprites: Sprites,
};

pub const Sprites = struct {};

pub const NameEntry = struct {
    name: []const u8,
    language: Lang,
};

pub const Lang = struct {
    name: []const u8,
};

pub const Index = struct {
    next: ?[]const u8,
    results: []const Result,
};

pub const Result = struct {
    url: []const u8,
};

pub fn request(comptime T: type, url: []const u8, gpa: Allocator, client: *http.Client) !struct { T, std.heap.ArenaAllocator } {
    var arena_parent = std.heap.ArenaAllocator.init(gpa);
    const arena = arena_parent.allocator();

    var writer = Writer.Allocating.init(gpa);
    defer writer.deinit();

    std.debug.print("{s}\n", .{url});

    var retry: usize = 0;
    const response = while (true) {
        if (retry >= retry_limit) return error.RetryLimitExceeded;

        if (client.fetch(.{
            .location = .{ .url = url },
            .response_writer = &writer.writer,
        })) |response| {
            break response;
        } else |e| {
            retry += 1;
            std.debug.print("Retry {} ({})\n", .{ retry, e });
        }
    };

    const orig = try writer.toOwnedSlice();
    const data = try arena.dupe(u8, orig);
    gpa.free(orig);

    if (response.status.class() != .success) {
        std.debug.print("{}\n", .{response.status});
        return error.HttpError;
    }

    return .{ try json.parseFromSliceLeaky(T, arena, data, .{
        .ignore_unknown_fields = true,
    }), arena_parent };
}

pub fn findName(names: []const NameEntry, lang: []const u8) ?[]const u8 {
    for (names) |name| {
        if (std.mem.eql(u8, name.language.name, lang)) {
            return name.name;
        }
    }

    return null;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const global_arena = init.arena.allocator();

    var client = http.Client{
        .allocator = gpa,
        .io = io,
    };
    defer client.deinit();

    var out = ArrayList([]const u8).empty;
    defer out.deinit(gpa);

    var url: []const u8 = try gpa.dupe(u8, api_base ++ pokemon_species);
    errdefer gpa.free(url);

    while (true) {
        const index, const index_arena = try request(Index, url, gpa, &client);
        defer index_arena.deinit();

        for (index.results) |result| {
            const species, const species_arena = try request(Species, result.url, gpa, &client);
            defer species_arena.deinit();

            for (species.varieties) |variety| {
                const pokemon, const pokemon_arena = try request(Pokemon, variety.pokemon.url, gpa, &client);
                defer pokemon_arena.deinit();

                for (pokemon.forms) |form_result| {
                    const form, const form_arena = try request(Form, form_result.url, gpa, &client);
                    defer form_arena.deinit();

                    const name = findName(form.names, english) orelse findName(species.names, english).?;

                    const form_id = if (pokemon.forms.len == 1 or form.is_default) "" else form.form_name;

                    const entry = try global_arena.print("{s} ({}{s}{s})", .{ name, pokemon.id, if (form_id.len == 0) "" else "-", form_id });

                    try out.append(gpa, entry);
                }
            }
        }

        gpa.free(url);

        if (index.next) |next| {
            url = try gpa.dupe(u8, next);
        } else {
            break;
        }
    }

    const stdout_file = File.stdout();
    var stdout = stdout_file.writer(io, &.{});

    try json.fmt(out.items, .{
        .whitespace = .minified,
    }).format(&stdout.interface);
}
