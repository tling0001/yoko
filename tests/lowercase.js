// check every latin-1 byte on both sides of the short string boundary
(function () {
    function lower(input, expected) {
        const flat = String.fromCharCode(...Array.from(input, c => c.charCodeAt(0)));
        if (input.toLowerCase() !== expected || flat.toLowerCase() !== expected)
            throw new Error('lowercase mismatch for ' + JSON.stringify(input));
    }
    lower('', '');
    for (let code = 0; code < 256; ++code) {
        const upper = (code >= 65 && code <= 90) ||
            (code >= 192 && code <= 222 && code !== 215);
        const c = String.fromCharCode(code);
        const expected = String.fromCharCode(upper ? code + 32 : code);
        lower(c, expected);
        for (const length of [2, 3, 4, 5, 7, 8, 9, 23, 24, 25]) {
            const pad = 'a'.repeat(length - 1);
            lower(c + pad, expected + pad);
            lower(pad + c, pad + expected);
        }
    }
    for (let i = 0; i < 24; ++i) {
        const left = 'a'.repeat(i);
        const right = '0'.repeat(23 - i);
        lower(left + 'Z' + right, left + 'z' + right);
        lower(left + 'À' + right, left + 'à' + right);
        lower(left + '@' + right, left + '@' + right);
        lower(left + '[' + right, left + '[' + right);
    }
    lower('Ā'.repeat(40).slice(3, 21), 'ā'.repeat(18));
    lower('A\u0130', 'ai\u0307');
    lower('éàÖÑ', 'éàöñ');
    if ('Istanbul'.toLocaleLowerCase('tr') !== 'ıstanbul' ||
        'Istanbul'.toLocaleLowerCase('en-US') !== 'istanbul')
        throw new Error('locale mismatch');
})();
