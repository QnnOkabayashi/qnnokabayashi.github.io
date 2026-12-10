SiteFilesInfo = provider(
    doc = "Transitive files staged into the final site output directory.",
    fields = {
        "files": "depset of struct(dest = str, file = File) entries.",
    },
)

FragmentInfo = provider(
    doc = "Renderable fragment produced by a template expansion, Markdown compile, or asset.",
    fields = {
        "head_htmls": "depset of HTML fragment Files to inject into a page's {{head}} slot.",
        "body_html": "File containing this target's rendered body HTML.",
    },
)

TemplateInfo = provider(
    doc = "Metadata for an unexpanded template file.",
    fields = {
        "src": "Source template File containing {{param}} placeholders.",
        "params": "List of expected parameter names validated at analysis time.",
    },
)

def _esc_html(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")

def _site_file_impl(ctx):
    src = ctx.file.src
    transitive = [ctx.attr.src[SiteFilesInfo].files] if SiteFilesInfo in ctx.attr.src else []
    return [
        DefaultInfo(files = depset([src])),
        SiteFilesInfo(
            files = depset(
                direct = [struct(dest = ctx.attr.dest or src.basename, file = src)],
                transitive = transitive,
            ),
        ),
    ]

site_file = rule(
    implementation = _site_file_impl,
    doc = "Publishes a static or generated file at a destination path in the built site.",
    attrs = {
        "src": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "File or single-output target to publish.",
        ),
        "dest": attr.string(
            doc = "Destination path relative to the site root. Defaults to src's basename.",
        ),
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
    doc = "Declares a parameterized template file and the static assets it references.",
    attrs = {
        "src": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "Template source file containing {{param}} placeholders.",
        ),
        "params": attr.string_list(
            doc = "Expected param specs: bare (exactly 1), `?` (0 or 1), `*` (0 or more), `+` (1 or more).",
        ),
        "deps": attr.label_list(
            providers = [SiteFilesInfo],
            doc = "Targets whose SiteFilesInfo files must be staged whenever this template is used.",
        ),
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
        FragmentInfo(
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
    doc = "Wraps an SVG image in a <figure> fragment and stages it under /assets/<name>/.",
    attrs = {
        "src": attr.label(
            allow_single_file = [".svg"],
            mandatory = True,
            doc = "SVG file to stage.",
        ),
        "alt": attr.string(doc = "Alt text for the rendered <img>."),
        "caption": attr.string(doc = "Optional <figcaption> text."),
        "width": attr.int(doc = "Optional width attribute in pixels."),
    },
)

def _parse_param(spec):
    if spec.endswith("?"):
        return spec[:-1], 0, 1
    if spec.endswith("*"):
        return spec[:-1], 0, None
    if spec.endswith("+"):
        return spec[:-1], 1, None
    return spec, 1, 1

def literal_string(value):
    """Wraps a plain string so expand_template passes it as inline text rather than a target label."""
    return struct(_literal_string = value)

def _unpack_args(args):
    arg_names = []
    arg_deps = []
    text_args = {}
    empty_args = []
    for arg_name, target in args.items():
        if type(target) == "struct" and hasattr(target, "_literal_string"):
            text_args[arg_name] = target._literal_string
        elif type(target) == "list":
            if not target:
                empty_args.append(arg_name)
            for t in target:
                arg_names.append(arg_name)
                arg_deps.append(t)
        else:
            arg_names.append(arg_name)
            arg_deps.append(target)
    return arg_names, arg_deps, text_args, empty_args

def _pair_args(ctx):
    if len(ctx.attr.arg_names) != len(ctx.attr.arg_deps):
        fail("arg_names and arg_deps must have the same length")
    return [
        (ctx.attr.arg_names[i], ctx.attr.arg_deps[i][FragmentInfo])
        for i in range(len(ctx.attr.arg_names))
    ]

def _add_body_args(cmd_args, inputs, named_args, specs):
    for name, frag in named_args:
        if frag.body_html:
            inputs.append(frag.body_html)
            cmd_args.add("--file")
            cmd_args.add("{}={}".format(specs[name][0], frag.body_html.path))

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

    head_htmls = ctx.attr.src[FragmentInfo].head_htmls if FragmentInfo in ctx.attr.src else depset()
    site_files = ctx.attr.src[SiteFilesInfo].files if SiteFilesInfo in ctx.attr.src else depset()

    return [
        DefaultInfo(files = depset([out])),
        FragmentInfo(
            head_htmls = head_htmls,
            body_html = out,
        ),
        SiteFilesInfo(files = site_files),
    ]

markdown = rule(
    implementation = _markdown_impl,
    doc = "Compiles a Markdown file (raw or expanded from a template) into an HTML fragment.",
    attrs = {
        "src": attr.label(
            allow_single_file = [".md"],
            mandatory = True,
            doc = "Markdown source file or expanded markdown target.",
        ),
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

    specs = {}
    for spec in tmpl.params:
        name, min_c, max_c = _parse_param(spec)
        specs[name] = (spec, min_c, max_c)

    counts = {}
    for name, _ in named_args:
        counts[name] = counts.get(name, 0) + 1
    for k in ctx.attr.text:
        counts[k] = counts.get(k, 0) + 1

    head_files = depset(transitive = [s.head_htmls for _, s in named_args]).to_list()
    if "head" in specs:
        counts["head"] = counts.get("head", 0) + len(head_files)
        outgoing_heads = depset()
    else:
        outgoing_heads = depset(head_files)

    provided_names = list(counts.keys()) + list(ctx.attr.empty_args)
    unexpected = [k for k in provided_names if k not in specs]
    if unexpected:
        fail("template {} unexpected params: {}".format(ctx.attr.template.label, unexpected))

    cmd_args = ctx.actions.args()
    cmd_args.add(src_file)
    cmd_args.add(out)
    inputs = [src_file]
    _add_body_args(cmd_args, inputs, named_args, specs)

    for k, v in ctx.attr.text.items():
        cmd_args.add("--text")
        cmd_args.add("{}={}".format(specs[k][0], _esc_html(v)))

    if "head" in specs:
        head_spec = specs["head"][0]
        for h in head_files:
            inputs.append(h)
            cmd_args.add("--file")
            cmd_args.add("{}={}".format(head_spec, h.path))

    for name, (spec, min_c, max_c) in specs.items():
        n = counts.get(name, 0)
        if n < min_c or (max_c != None and n > max_c):
            fail("template {} param `{}` expected {}, got {}".format(
                ctx.attr.template.label,
                spec,
                "{}..{}".format(min_c, max_c if max_c != None else "*"),
                n,
            ))
        if n == 0:
            cmd_args.add("--text")
            cmd_args.add(spec + "=")

    ctx.actions.run(
        executable = ctx.executable._renderer,
        arguments = [cmd_args],
        inputs = inputs,
        outputs = [out],
        mnemonic = "ExpandTemplate",
    )

    return [
        DefaultInfo(files = depset([out])),
        FragmentInfo(
            head_htmls = outgoing_heads,
            body_html = out,
        ),
        SiteFilesInfo(
            files = depset(
                transitive = [d[SiteFilesInfo].files for d in all_deps],
            ),
        ),
    ]

_expand_template = rule(
    implementation = _expand_template_impl,
    attrs = {
        "template": attr.label(providers = [TemplateInfo, SiteFilesInfo], mandatory = True),
        "arg_names": attr.string_list(),
        "arg_deps": attr.label_list(providers = [FragmentInfo, SiteFilesInfo]),
        "data": attr.label_list(providers = [SiteFilesInfo]),
        "text": attr.string_dict(),
        "empty_args": attr.string_list(),
        "_renderer": attr.label(
            default = "//tools:expand_template",
            executable = True,
            cfg = "exec",
        ),
    },
)

def expand_template(name, template, args = {}, **kwargs):
    """Instantiates a `template` target by substituting its `{{param}}` placeholders.

    Transitive `<head>` fragments from `args` propagate upward unless the template
    declares `head` in `params`, in which case they are consumed automatically.

    Args:
        name: Target name.
        template: Label of the `template` rule to instantiate.
        args: Dict mapping parameter names to a FragmentInfo target, a list of
            FragmentInfo targets (joined by newlines), or `literal_string(...)`.
        **kwargs: Forwarded to the underlying rule (e.g. `data`, `visibility`).
    """
    arg_names, arg_deps, text_args, empty_args = _unpack_args(args)
    _expand_template(
        name = name,
        template = template,
        arg_names = arg_names,
        arg_deps = arg_deps,
        text = text_args,
        empty_args = empty_args,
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
    doc = "Bundles all transitive SiteFilesInfo outputs into a deployable site directory.",
    attrs = {
        "deps": attr.label_list(
            providers = [SiteFilesInfo],
            mandatory = True,
            doc = "Root targets whose transitive SiteFilesInfo files form the site.",
        ),
    },
)
