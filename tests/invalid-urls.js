// Urls that schedule() rejects. The native code of Android does the same, because nobody has checked the http option of a push.
module.exports = ['', '/relative', 'ftp://127.0.0.1/', 'http:///x', 'http://?token=secret', 'http://:80/', 'http://127.0.0.1:x/',
    'http://user:secret@127.0.0.1/', 'http://exa mple/?token=secret', 'http://m\u00fcller.de/', 'http://127.0.0.1/\u00fc', 'http://127.0.0.1/a|b',
    'http://127.0.0.1/{id}', 'http://127.0.0.1/?x[]=1', 'http://127.0.0.1/100%', 'http://127.0.0.1/%zz', 'http://127.0.0.1/#x', 'http://127.0.0.1/\n'];
