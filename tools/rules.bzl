SiteFilesInfo = provider(
    fields = ["files"],
)

BlogSlotInfo = provider(
    fields = ["head_htmls", "body_html"],
)

TemplateInfo = provider(
    fields = ["src", "params"],
)

def _esc_html(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")

def _static_asset_impl(ctx):
    src = ctx.file.src
    return [
        DefaultInfo(files = depset([src])),
        SiteFilesInfo(files = depset([struct(dest = ctx.attr.dest or src.basename, file = src)])),
    ]

static_asset = rule(
    implementation = _static_asset_impl,
    attrs = {
        "src": attr.label(allow_single_file = True, mandatory = True),
        "dest": attr.string(),
    },
)

def _template_impl(ctx):
    return [
        DefaultInfo(files = depset([ctx.file.src])),
        TemplateInfo(
            src = ctx.file.src,
            params = ctx.attr.params,
        ),
        SiteFilesInfo(
            files = depset(transitive = [d[SiteFilesInfo].files for d in ctx.attr.deps]),
        ),
    ]

template = rule(
    implementation = _template_impl,
    attrs = {
        "src": attr.label(allow_single_file = True, mandatory = True),
        "params": attr.string_list(),
        "deps": attr.label_list(providers = [SiteFilesInfo]),
    },
)

def _svg_asset_impl(ctx):
    name = ctx.label.name
    src = ctx.file.src
    width_attr = ' width="{}"'.format(ctx.attr.width) if ctx.attr.width else ""
    img = '<img src="/assets/{name}/{file}" alt="{alt}"{width}/>'.format(
        name = name,
        file = src.basename,
        alt = _esc_html(ctx.attr.alt),
        width = width_attr,
    )
    lines = ["<figure>", "  " + img]
    if ctx.attr.caption:
        lines.append("  <figcaption>{}</figcaption>".format(_esc_html(ctx.attr.caption)))
    lines.append("</figure>")

    body_html = ctx.actions.declare_file(name + ".body.html")
    ctx.actions.write(output = body_html, content = "\n".join(lines) + "\n")

    return [
        DefaultInfo(files = depset([src, body_html])),
        BlogSlotInfo(
            head_htmls = depset(),
            body_html = body_html,
        ),
        SiteFilesInfo(
            files = depset([
                struct(dest = "assets/{}/{}".format(name, src.basename), file = src),
            ]),
        ),
    ]

svg_asset = rule(
    implementation = _svg_asset_impl,
    attrs = {
        "src": attr.label(allow_single_file = [".svg"], mandatory = True),
        "alt": attr.string(),
        "caption": attr.string(),
        "width": attr.int(),
    },
)

def literal_string(value):
    return struct(_literal_string = value)

def _unpack_args(args):
    arg_names = []
    arg_deps = []
    text_args = {}
    for arg_name, target in args.items():
        if type(target) == "struct" and hasattr(target, "_literal_string"):
            text_args[arg_name] = target._literal_string
        else:
            targets = target if type(target) == "list" else [target]
            for t in targets:
                arg_names.append(arg_name)
                arg_deps.append(t)
    return arg_names, arg_deps, text_args

def _pair_args(ctx):
    if len(ctx.attr.arg_names) != len(ctx.attr.arg_deps):
        fail("arg_names and arg_deps must have the same length")
    return [
        (ctx.attr.arg_names[i], ctx.attr.arg_deps[i][BlogSlotInfo])
        for i in range(len(ctx.attr.arg_names))
    ]

def _add_body_args(cmd_args, inputs, named_args):
    for name, slot in named_args:
        if slot.body_html:
            inputs.append(slot.body_html)
            cmd_args.add("--slot")
            cmd_args.add("{}={}".format(name, slot.body_html.path))

def _markdown_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".html")

    args = ctx.actions.args()
    args.add(ctx.file.src)
    args.add(out)

    ctx.actions.run(
        executable = ctx.executable._renderer,
        arguments = [args],
        inputs = [ctx.file.src],
        outputs = [out],
        mnemonic = "RenderMarkdown",
    )

    head_htmls = ctx.attr.src[BlogSlotInfo].head_htmls if BlogSlotInfo in ctx.attr.src else depset()
    site_files = ctx.attr.src[SiteFilesInfo].files if SiteFilesInfo in ctx.attr.src else depset()

    return [
        DefaultInfo(files = depset([out])),
        BlogSlotInfo(
            head_htmls = head_htmls,
            body_html = out,
        ),
        SiteFilesInfo(files = site_files),
    ]

markdown = rule(
    implementation = _markdown_impl,
    attrs = {
        "src": attr.label(allow_single_file = [".md"], mandatory = True),
        "_renderer": attr.label(
            default = "//tools:render_md",
            executable = True,
            cfg = "exec",
        ),
    },
)

def _expand_template_impl(ctx):
    tmpl = ctx.attr.template[TemplateInfo]
    src_file = tmpl.src
    ext = ("." + src_file.extension) if src_file.extension else ""
    out = ctx.actions.declare_file(ctx.label.name + ".expanded" + ext)
    named_args = _pair_args(ctx)
    all_deps = [ctx.attr.template] + list(ctx.attr.arg_deps) + list(ctx.attr.data)

    provided = {name: True for name, _ in named_args}
    for k in ctx.attr.text:
        provided[k] = True
    expected = {p: True for p in tmpl.params}
    if "head" in expected:
        provided["head"] = True
    missing = [p for p in expected if p not in provided]
    unexpected = [p for p in provided if p not in expected]
    if missing:
        fail("template {} missing params: {}".format(ctx.attr.template.label, missing))
    if unexpected:
        fail("template {} unexpected params: {}".format(ctx.attr.template.label, unexpected))

    cmd_args = ctx.actions.args()
    cmd_args.add(src_file)
    cmd_args.add(out)
    inputs = [src_file]
    _add_body_args(cmd_args, inputs, named_args)

    for k, v in ctx.attr.text.items():
        cmd_args.add("--text")
        cmd_args.add("{}={}".format(k, _esc_html(v)))

    head_files = depset(transitive = [s.head_htmls for _, s in named_args])
    if "head" in expected:
        if "head" not in ctx.attr.text:
            cmd_args.add("--text")
            cmd_args.add("head=")
        for h in head_files.to_list():
            inputs.append(h)
            cmd_args.add("--slot")
            cmd_args.add("head=" + h.path)
        outgoing_heads = depset()
    else:
        outgoing_heads = head_files

    ctx.actions.run(
        executable = ctx.executable._renderer,
        arguments = [cmd_args],
        inputs = inputs,
        outputs = [out],
        mnemonic = "ExpandTemplate",
    )

    return [
        DefaultInfo(files = depset([out])),
        BlogSlotInfo(
            head_htmls = outgoing_heads,
            body_html = out,
        ),
        SiteFilesInfo(
            files = depset(
                direct = [struct(dest = ctx.attr.out, file = out)] if ctx.attr.out else [],
                transitive = [d[SiteFilesInfo].files for d in all_deps],
            ),
        ),
    ]

_expand_template = rule(
    implementation = _expand_template_impl,
    attrs = {
        "template": attr.label(providers = [TemplateInfo, SiteFilesInfo], mandatory = True),
        "out": attr.string(),
        "arg_names": attr.string_list(),
        "arg_deps": attr.label_list(providers = [BlogSlotInfo, SiteFilesInfo]),
        "data": attr.label_list(providers = [SiteFilesInfo]),
        "text": attr.string_dict(),
        "_renderer": attr.label(
            default = "//tools:expand_template",
            executable = True,
            cfg = "exec",
        ),
    },
)

def expand_template(name, template, args = {}, **kwargs):
    arg_names, arg_deps, text_args = _unpack_args(args)
    _expand_template(
        name = name,
        template = template,
        arg_names = arg_names,
        arg_deps = arg_deps,
        text = text_args,
        **kwargs
    )

def _blog_site_impl(ctx):
    out_dir = ctx.actions.declare_directory(ctx.label.name)
    entries = depset(
        transitive = [d[SiteFilesInfo].files for d in ctx.attr.deps],
    ).to_list()

    inputs = []
    cmds = [
        "set -e",
        'OUT="{}"'.format(out_dir.path),
        'mkdir -p "$OUT"',
    ]

    seen = {}
    for entry in entries:
        dest = entry.dest
        f = entry.file
        if dest in seen:
            if seen[dest] != f:
                fail("duplicate site output path: " + dest)
            continue
        seen[dest] = f
        inputs.append(f)
        if "/" in dest:
            parent = dest.rsplit("/", 1)[0]
            cmds.append('mkdir -p "$OUT/{}" && cp "{}" "$OUT/{}"'.format(parent, f.path, dest))
        else:
            cmds.append('cp "{}" "$OUT/{}"'.format(f.path, dest))

    ctx.actions.run_shell(
        inputs = inputs,
        outputs = [out_dir],
        command = "\n".join(cmds),
        mnemonic = "BundleBlogSite",
    )

    return [DefaultInfo(files = depset([out_dir]))]

blog_site = rule(
    implementation = _blog_site_impl,
    attrs = {
        "deps": attr.label_list(providers = [SiteFilesInfo], mandatory = True),
    },
)
