BlogSlotInfo = provider(
    fields = ["name", "files", "head_html", "body_html"],
)

BlogPostInfo = provider(
    fields = ["slug", "html", "title", "date", "redirect_from", "slots"],
)

PostSectionInfo = provider(
    fields = ["title", "posts"],
)

def _esc_html(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")

def _svg_asset_impl(ctx):
    name = ctx.label.name
    src = ctx.file.src
    width_attr = ' width="{}"'.format(ctx.attr.width) if ctx.attr.width else ""
    img = '<img src="../assets/{name}/{file}" alt="{alt}"{width}/>'.format(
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
            name = name,
            files = depset([src]),
            head_html = None,
            body_html = body_html,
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

def _add_slot_args(args, inputs, slots):
    for slot in slots:
        if slot.body_html:
            inputs.append(slot.body_html)
            args.add("--slot")
            args.add("{}={}".format(slot.name, slot.body_html.path))
        if slot.head_html:
            inputs.append(slot.head_html)
            args.add("--head")
            args.add(slot.head_html)

def _html_post_impl(ctx):
    slug = ctx.attr.slug or ctx.label.name
    out = ctx.actions.declare_file(slug + ".html")
    slots = [d[BlogSlotInfo] for d in ctx.attr.deps]

    args = ctx.actions.args()
    args.add(ctx.file._template)
    args.add(ctx.file.src)
    args.add(out)

    inputs = [ctx.file._template, ctx.file.src]
    _add_slot_args(args, inputs, slots)

    ctx.actions.run(
        executable = ctx.executable._renderer,
        arguments = [args],
        inputs = inputs,
        outputs = [out],
        mnemonic = "RenderPost",
    )

    return [
        DefaultInfo(files = depset([out])),
        BlogPostInfo(
            slug = slug,
            html = out,
            title = ctx.attr.title or None,
            date = ctx.attr.date or None,
            redirect_from = ctx.attr.redirect_from or None,
            slots = depset(slots),
        ),
    ]

html_post = rule(
    implementation = _html_post_impl,
    attrs = {
        "src": attr.label(allow_single_file = [".html"], mandatory = True),
        "title": attr.string(),
        "date": attr.string(),
        "slug": attr.string(),
        "redirect_from": attr.string(),
        "deps": attr.label_list(providers = [BlogSlotInfo]),
        "_template": attr.label(
            default = "//site:post.html",
            allow_single_file = True,
        ),
        "_renderer": attr.label(
            default = "//tools:render_html",
            executable = True,
            cfg = "exec",
        ),
    },
)

def _md_post_impl(ctx):
    slug = ctx.attr.slug or ctx.label.name
    out = ctx.actions.declare_file(slug + ".html")
    slots = [d[BlogSlotInfo] for d in ctx.attr.deps]

    args = ctx.actions.args()
    args.add(ctx.file._template)
    args.add(ctx.file.src)
    args.add(out)
    args.add(ctx.attr.title)
    args.add(ctx.attr.date)

    inputs = [ctx.file._template, ctx.file.src]
    _add_slot_args(args, inputs, slots)

    ctx.actions.run(
        executable = ctx.executable._renderer,
        arguments = [args],
        inputs = inputs,
        outputs = [out],
        mnemonic = "RenderPost",
    )

    return [
        DefaultInfo(files = depset([out])),
        BlogPostInfo(
            slug = slug,
            html = out,
            title = ctx.attr.title,
            date = ctx.attr.date,
            redirect_from = ctx.attr.redirect_from or None,
            slots = depset(slots),
        ),
    ]

md_post = rule(
    implementation = _md_post_impl,
    attrs = {
        "src": attr.label(allow_single_file = [".md"], mandatory = True),
        "title": attr.string(mandatory = True),
        "date": attr.string(mandatory = True),
        "slug": attr.string(),
        "redirect_from": attr.string(),
        "deps": attr.label_list(providers = [BlogSlotInfo]),
        "_template": attr.label(
            default = "//site:post.html",
            allow_single_file = True,
        ),
        "_renderer": attr.label(
            default = "//tools:render_md",
            executable = True,
            cfg = "exec",
        ),
    },
)

def _post_section_impl(ctx):
    posts = [p[BlogPostInfo] for p in ctx.attr.posts]
    return [
        DefaultInfo(files = depset([p.html for p in posts])),
        PostSectionInfo(
            title = ctx.attr.title,
            posts = posts,
        ),
    ]

post_section = rule(
    implementation = _post_section_impl,
    attrs = {
        "title": attr.string(mandatory = True),
        "posts": attr.label_list(providers = [BlogPostInfo]),
    },
)

def _render_sections(sections):
    blocks = []
    for section in sections:
        heading = "    <h2>{}</h2>".format(_esc_html(section.title))
        if not section.posts:
            blocks.append(heading + "\n    <p>There's nothing here yet.</p>")
        else:
            items = []
            for p in section.posts:
                year_html = ' <span class="muted">{}</span>'.format(p.date.split(" ")[-1]) if p.date else ""
                items.append(
                    '      <li><a href="posts/{slug}.html">{title}</a>{year}</li>'.format(
                        slug = p.slug,
                        title = _esc_html(p.title or p.slug),
                        year = year_html,
                    ),
                )
            blocks.append(heading + "\n    <ul>\n" + "\n".join(items) + "\n    </ul>")
    return "\n\n".join(blocks)

def _blog_site_impl(ctx):
    out_dir = ctx.actions.declare_directory(ctx.label.name)
    sections = [s[PostSectionInfo] for s in ctx.attr.sections]

    rendered_index = ctx.actions.declare_file(ctx.label.name + "_index.html")
    ctx.actions.expand_template(
        template = ctx.file.index,
        output = rendered_index,
        substitutions = {"{{sections}}": _render_sections(sections)},
    )

    inputs = [rendered_index, ctx.file.style]

    cmds = [
        "set -e",
        'OUT="{}"'.format(out_dir.path),
        'mkdir -p "$OUT/posts"',
        'cp "{}" "$OUT/index.html"'.format(rendered_index.path),
        'cp "{}" "$OUT/style.css"'.format(ctx.file.style.path),
    ]

    if ctx.file.favicon:
        inputs.append(ctx.file.favicon)
        cmds.append('cp "{}" "$OUT/{}"'.format(ctx.file.favicon.path, ctx.file.favicon.basename))

    seen_assets = {}
    for section in sections:
        for info in section.posts:
            inputs.append(info.html)
            filename = info.slug + ".html"
            cmds.append('cp "{}" "$OUT/posts/{}"'.format(info.html.path, filename))
            for slot in info.slots.to_list():
                for f in slot.files.to_list():
                    dest = "assets/{}/{}".format(slot.name, f.basename)
                    if dest in seen_assets:
                        if seen_assets[dest] != f:
                            fail("duplicate asset output path: " + dest)
                    else:
                        seen_assets[dest] = f
                        inputs.append(f)
                        cmds.append(
                            'mkdir -p "$OUT/assets/{name}" && cp "{src}" "$OUT/{dest}"'.format(
                                name = slot.name,
                                src = f.path,
                                dest = dest,
                            ),
                        )
            if info.redirect_from:
                redir = ctx.actions.declare_file("redirects/{}/index.html".format(info.redirect_from))
                ctx.actions.write(
                    output = redir,
                    content = (
                        "<!doctype html>\n"
                        + '<meta charset="utf-8">\n'
                        + '<link rel="canonical" href="/posts/{}">\n'.format(filename)
                        + '<meta http-equiv="refresh" content="0; url=../posts/{}">\n'.format(filename)
                        + '<a href="../posts/{}">Redirecting…</a>\n'.format(filename)
                    ),
                )
                inputs.append(redir)
                cmds.append(
                    'mkdir -p "$OUT/{r}" && cp "{src}" "$OUT/{r}/index.html"'.format(
                        r = info.redirect_from,
                        src = redir.path,
                    ),
                )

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
        "index": attr.label(allow_single_file = [".html"], mandatory = True),
        "style": attr.label(allow_single_file = [".css"], mandatory = True),
        "favicon": attr.label(allow_single_file = [".svg", ".ico", ".png"]),
        "sections": attr.label_list(providers = [PostSectionInfo], mandatory = True),
    },
)
