BlogWidgetInfo = provider(
    fields = ["name", "files", "head_html", "body_html"],
)

BlogPostInfo = provider(
    fields = ["slug", "html", "title", "date", "redirect_from", "widgets"],
)

def _html_post_impl(ctx):
    slug = ctx.attr.slug or ctx.label.name
    out = ctx.actions.declare_file(slug + ".html")

    args = ctx.actions.args()
    args.add("html")
    args.add(ctx.file._template)
    args.add(ctx.file.src)
    args.add(out)

    ctx.actions.run(
        executable = ctx.executable._renderer,
        arguments = [args],
        inputs = [ctx.file._template, ctx.file.src],
        outputs = [out],
        mnemonic = "RenderPost",
    )

    return [
        DefaultInfo(files = depset([out])),
        BlogPostInfo(
            slug = slug,
            html = out,
            title = None,
            date = None,
            redirect_from = ctx.attr.redirect_from or None,
            widgets = depset([d[BlogWidgetInfo] for d in ctx.attr.deps]),
        ),
    ]

html_post = rule(
    implementation = _html_post_impl,
    attrs = {
        "src": attr.label(allow_single_file = [".html"], mandatory = True),
        "slug": attr.string(),
        "redirect_from": attr.string(),
        "deps": attr.label_list(providers = [BlogWidgetInfo]),
        "_template": attr.label(
            default = "//src:post.html",
            allow_single_file = True,
        ),
        "_renderer": attr.label(
            default = "//generate:render_post",
            executable = True,
            cfg = "exec",
        ),
    },
)

def _md_post_impl(ctx):
    slug = ctx.attr.slug or ctx.label.name
    out = ctx.actions.declare_file(slug + ".html")

    args = ctx.actions.args()
    args.add("md")
    args.add(ctx.file._template)
    args.add(ctx.file.src)
    args.add(out)
    args.add(ctx.attr.title)
    args.add(ctx.attr.date)

    ctx.actions.run(
        executable = ctx.executable._renderer,
        arguments = [args],
        inputs = [ctx.file._template, ctx.file.src],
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
            widgets = depset([d[BlogWidgetInfo] for d in ctx.attr.deps]),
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
        "deps": attr.label_list(providers = [BlogWidgetInfo]),
        "_template": attr.label(
            default = "//src:post.html",
            allow_single_file = True,
        ),
        "_renderer": attr.label(
            default = "//generate:render_post",
            executable = True,
            cfg = "exec",
        ),
    },
)

def _blog_site_impl(ctx):
    out_dir = ctx.actions.declare_directory(ctx.label.name)
    inputs = [ctx.file.index, ctx.file.style]
    media_files = ctx.files.media
    inputs.extend(media_files)

    cmds = [
        "set -e",
        'OUT="{}"'.format(out_dir.path),
        'mkdir -p "$OUT/posts"',
        'cp "{}" "$OUT/index.html"'.format(ctx.file.index.path),
        'cp "{}" "$OUT/style.css"'.format(ctx.file.style.path),
    ]

    if ctx.file.favicon:
        inputs.append(ctx.file.favicon)
        cmds.append('cp "{}" "$OUT/{}"'.format(ctx.file.favicon.path, ctx.file.favicon.basename))

    if media_files:
        cmds.append('mkdir -p "$OUT/media"')
        for m in media_files:
            cmds.append('cp "{}" "$OUT/media/{}"'.format(m.path, m.basename))

    for p in ctx.attr.posts:
        info = p[BlogPostInfo]
        inputs.append(info.html)
        filename = info.slug + ".html"
        cmds.append('cp "{}" "$OUT/posts/{}"'.format(info.html.path, filename))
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
        "media": attr.label_list(allow_files = True),
        "posts": attr.label_list(providers = [BlogPostInfo], mandatory = True),
    },
)
