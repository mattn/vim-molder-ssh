let s:ssh_cmd = get(g:, 'molder_ssh_cmd', 'ssh')

" Parse ssh:// URL and return connection info
function! s:parse_ssh_url(url) abort
  let l:match = matchlist(a:url, '^ssh://\(\([^@]\+\)@\)\?\([^/:]\+\)\(:\(\d\+\)\)\?\(/.*\)\?$')
  if empty(l:match)
    return {}
  endif

  let l:user = l:match[2]
  let l:host = l:match[3]
  let l:port = l:match[5]
  let l:remote_path = empty(l:match[6]) ? '/' : l:match[6]

  let l:ssh_prefix = empty(l:user) ? l:host : l:user . '@' . l:host

  let l:result = {}
  let l:result.user = l:user
  let l:result.host = l:host
  let l:result.port = l:port
  let l:result.path = l:remote_path
  let l:result.prefix = l:ssh_prefix
  return l:result
endfunction

" Build ssh command with port option
function! s:build_ssh_cmd(info) abort
  let l:cmd = s:ssh_cmd
  if !empty(a:info.port)
    let l:cmd .= ' -p ' . a:info.port
  endif
  let l:cmd .= ' ' . shellescape(a:info.prefix)
  return l:cmd
endfunction

" Download file content via ssh cat
function! s:download_file(info) abort
  let l:cmd = s:build_ssh_cmd(a:info) . ' ' . shellescape('cat ' . a:info.path)
  let l:lines = systemlist(l:cmd)
  if v:shell_error != 0
    call molder#error('Failed to download file')
    return []
  endif
  return l:lines
endfunction

" Upload file content via ssh tee
function! s:upload_file(info, lines) abort
  let l:cmd = s:build_ssh_cmd(a:info) . ' ' . shellescape('tee ' . a:info.path)
  call systemlist(l:cmd, a:lines)
  return v:shell_error == 0
endfunction

" Detect and set filetype based on filename
function! s:detect_filetype(filepath) abort
  let l:filename = fnamemodify(a:filepath, ':t')
  if !empty(l:filename)
    let l:save_bufname = bufname('%')
    silent! execute 'file ' . fnameescape(l:filename)
    filetype detect
    if !empty(l:save_bufname)
      silent! execute 'file ' . fnameescape(l:save_bufname)
    endif
  endif
endfunction

function! molder#handler#ssh#init(path) abort
  if a:path !~# '^ssh://'
    return ''
  endif

  let l:info = s:parse_ssh_url(a:path)
  if empty(l:info)
    return ''
  endif

  " Get file list using ls command
  let l:cmd = s:build_ssh_cmd(l:info) . ' "ls -1Ap ' . shellescape(l:info.path) . '"'
  let l:output = systemlist(l:cmd)

  if v:shell_error != 0
    call molder#error('Failed to list files: ' . join(l:output, ' '))
    return ''
  endif

  " Store connection info for later use
  let b:molder_ssh_info = l:info

  " Ensure dir ends with /
  let l:dir = a:path
  if l:dir !~# '/$'
    let l:dir .= '/'
  endif

  return {'dir': l:dir, 'files': l:output}
endfunction

function! molder#handler#ssh#open(path, is_dir) abort
  if a:is_dir
    " Open directory
    exe 'edit' fnameescape(a:path)
  else
    let l:info = s:parse_ssh_url(a:path)
    if empty(l:info)
      call molder#error('Invalid SSH path: ' . a:path)
      return
    endif

    let l:result = s:download_file(l:info)
    if empty(l:result)
      return
    endif

    " Open new buffer with split setting
    let l:split = get(g:, 'molder_open_split', 'edit')
    if l:split ==# 'edit'
      enew
    else
      execute l:split
      enew
    endif
    noautocmd silent file `=a:path`
    call setline(1, l:result)
    setlocal buftype=acwrite

    " Mark buffer as handled by protocol handler
    let b:molder_protocol_handled = 1

    " Store info for upload
    let b:molder_ssh_info = l:info
    let b:molder_ssh_remote_path = a:path

    call s:detect_filetype(l:info.path)

    " Note: BufWriteCmd is already set by plugin/molder.vim for *://* patterns
    " No need to set up additional autocmd here
  endif
endfunction

function! molder#handler#ssh#up(path) abort
  " Remove trailing slash and get parent
  let l:path = substitute(a:path, '/$', '', '')
  let l:match = matchlist(l:path, '^\(ssh://[^/]\+\)\(/.*\)\?$')
  if empty(l:match)
    return ''
  endif

  let l:base = l:match[1]
  let l:dir = l:match[2]

  if empty(l:dir) || l:dir ==# '/'
    return ''
  endif

  " Get parent directory
  let l:parent = fnamemodify(l:dir, ':h')
  if l:parent ==# '.'
    let l:parent = '/'
  endif

  return l:base . l:parent
endfunction

function! molder#handler#ssh#read(path) abort
  let l:info = s:parse_ssh_url(a:path)
  if empty(l:info)
    call molder#error('Invalid SSH path: ' . a:path)
    return
  endif

  let l:lines = s:download_file(l:info)
  if empty(l:lines)
    return
  endif

  " Load content into buffer
  setlocal modifiable noreadonly buftype=acwrite
  silent 1,$delete _
  call setline(1, l:lines)
  setlocal nomodified

  " Mark buffer as handled by protocol handler
  let b:molder_protocol_handled = 1

  " Store info for upload
  let b:molder_ssh_info = l:info
  let b:molder_ssh_remote_path = a:path

  call s:detect_filetype(l:info.path)
endfunction

function! molder#handler#ssh#write(path) abort
  if !exists('b:molder_ssh_info')
    return
  endif

  if !s:upload_file(b:molder_ssh_info, getline(1, '$'))
    call molder#error('Failed to upload file')
  else
    setlocal nomodified
    echo 'Uploaded to ' . b:molder_ssh_remote_path
  endif
endfunction
