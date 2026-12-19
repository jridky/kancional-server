"use strict";

// Optional. You will see this name in eg. 'ps' or 'top' command
process.title = 'kancional-ws';

// Global constants
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

// Password is kept outside the web root. It can also be supplied through
// KANCIONAL_PASSWORD (or KANCIONAL_PASSWORD_FILE) for service deployments.
const passwordFile = process.env.KANCIONAL_PASSWORD_FILE || '/etc/kancional-server-password';
let passwd = process.env.KANCIONAL_PASSWORD;
if (!passwd) {
    try {
        passwd = fs.readFileSync(passwordFile, 'utf8').trim();
    } catch (err) {
        console.error('Cannot read password file ' + passwordFile + ': ' + err.message);
        process.exit(1);
    }
}
if (!passwd || passwd === 'SET-YOUR-PASSWORD' || passwd.length < 8) {
    console.error('Kancional server: configure a password of at least 8 characters via KANCIONAL_PASSWORD or ' + passwordFile);
    process.exit(1);
}

const md5 = function(value) {
    return crypto.createHash('md5').update(String(value)).digest('hex');
};

function timingSafeStringEqual(a, b) {
    if (typeof a !== 'string' || typeof b !== 'string') {
        return false;
    }
    const ab = Buffer.from(a, 'utf8');
    const bb = Buffer.from(b, 'utf8');
    return ab.length === bb.length && crypto.timingSafeEqual(ab, bb);
}

const imagesDir = "/var/www/server/images";
const imageFile = path.join(imagesDir, "obrazek.webp");
if (!fs.existsSync(imagesDir)) {
    fs.mkdirSync(imagesDir, { recursive: true });
}

// Port where we'll run the websocket server
var webSocketsServerPort = 2020;
// websocket and http servers
var webSocketServer = require('/var/www/server/node_modules/websocket').server;
var http = require('http');

const myFile = "/var/www/server/number";
const MAX_IMAGE_BYTES = 5 * 1024 * 1024;
const MAX_TEXT_BYTES = 64 * 1024;
const MAX_CLIENTS = 500;
const STATE_FIELDS = ['song', 'verse', 'source', 'package', 'psalm', 'verseText', 'time', 'songbook'];

function readState() {
    return new Promise(function(resolve) {
        fs.readFile(myFile, 'utf8', function(err, data) {
            var d;
            if (err) {
                d = {};
            } else {
                try {
                    var fields = JSON.parse(data);
                    d = {
                        song: fields.song,
                        verse: fields.verse,
                        source: fields.source,
                        package: fields.package,
                        psalm: fields.psalm,
                        verseText: fields.verseText,
                        time: fields.time,
                        tv: tvStatus,
                        songbook: fields.songbook
                    };
                    if (fields.time == "0") {
                        d = {};
                    }
                } catch (e) {
                    console.log("Error parsing state file");
                    d = {};
                }
            }
            resolve(JSON.stringify(d));
        });
    });
}

/**
 * Global variables
 */
// list of currently connected clients (users)
var clients = new Set();
var tvStatus = true;
// Failed authentication counters per IP address
var authFailures = new Map();

function clientIp(request) {
    return (request.socket && request.socket.remoteAddress) || 'unknown';
}

function isRateLimited(ip) {
    const now = Date.now();
    const record = authFailures.get(ip);
    if (!record) {
        return false;
    }
    if (now > record.resetAt) {
        authFailures.delete(ip);
        return false;
    }
    return record.count >= 20;
}

function recordAuthFailure(ip) {
    const now = Date.now();
    let record = authFailures.get(ip);
    if (!record || now > record.resetAt) {
        record = { count: 0, resetAt: now + 60000 };
    }
    record.count += 1;
    authFailures.set(ip, record);
    return record.count;
}

const authCleanupTimer = setInterval(function() {
    const now = Date.now();
    for (const [ip, record] of authFailures.entries()) {
        if (now > record.resetAt) {
            authFailures.delete(ip);
        }
    }
}, 60000);
if (authCleanupTimer.unref) {
    authCleanupTimer.unref();
}

/**
 * HTTP server
 */
var server = http.createServer(function(request, response) {
    const requestPath = (request.url || '').split('?')[0];

    if (request.method === 'GET' && requestPath === '/images/obrazek.webp') {
        fs.readFile(imageFile, function(err, data) {
            if (err) {
                response.writeHead(404, { 'Content-Type': 'text/plain' });
                response.end('Not found');
                return;
            }
            response.writeHead(200, {
                'Content-Type': 'image/webp',
                'X-Content-Type-Options': 'nosniff',
                'Cache-Control': 'no-store'
            });
            response.end(data);
        });
        return;
    }

    readState().then(function(json) {
        response.writeHead(200, {
            'Content-Type': 'application/json',
            'Cache-Control': 'no-store',
            'X-Content-Type-Options': 'nosniff'
        });
        response.write(json);
        response.end();
    });
});

server.listen(webSocketsServerPort, function() {
    console.log((new Date()) + " Server is listening on port "
        + webSocketsServerPort);
});

/**
 * WebSocket server
 */
var wsServer = new webSocketServer({
    httpServer: server,
    maxReceivedFrameSize: 10 * 1024 * 1024,
    maxReceivedMessageSize: 10 * 1024 * 1024
});

let fsWait = false;

fs.watch(myFile, (event, filename) => {
    if (fsWait) return;
    fsWait = setTimeout(() => {
        fsWait = false;
    }, 100);
    readState().then(function(json) {
        clients.forEach(function send(connection) {
            try {
                connection.sendUTF(json);
            } catch (e) {
                clients.delete(connection);
            }
        });
    });
});

// This callback function is called every time someone
// tries to connect to the WebSocket server
wsServer.on('request', function(request) {
    var ip = clientIp(request);
    var origin = typeof request.origin === 'string' ? request.origin : '';
    console.log((new Date()) + ' New connection from origin '
        + origin + ' - IP: ' + ip + '.');

    if (isRateLimited(ip)) {
        request.reject(429, 'Too Many Requests');
        return;
    }

    var connection = request.accept(null, request.origin);
    connection.isAuthenticated = false;

    clients.add(connection);
    if (clients.size > MAX_CLIENTS) {
        connection.close(1013, 'Too many clients');
        return;
    }

    readState().then(function(json) {
        connection.sendUTF(json);
    }).catch(function() {
        connection.sendUTF('{}');
    });

    // user disconnected
    connection.on('close', function() {
        console.log((new Date()) + ' Closing connection from origin ' + origin + ' - IP ' + ip + '.');
        // remove user from the list of connected clients
        clients.delete(connection);
    });

    // user sent some message
    connection.on('message', function(message) {
        if (message.type === 'binary') {
            if (!connection.isAuthenticated) {
                connection.sendUTF('no');
                return;
            }
            if (!Buffer.isBuffer(message.binaryData) ||
                message.binaryData.length < 12 ||
                message.binaryData.length > MAX_IMAGE_BYTES ||
                message.binaryData.slice(0, 4).toString('ascii') !== 'RIFF' ||
                message.binaryData.slice(8, 12).toString('ascii') !== 'WEBP') {
                connection.sendUTF('img_err');
                return;
            }
            const tmpFile = imageFile + '.tmp';
            fs.writeFile(tmpFile, message.binaryData, function(err) {
                if (err) {
                    fs.unlink(tmpFile, function() {});
                    connection.sendUTF('img_err');
                    return;
                }
                fs.rename(tmpFile, imageFile, function(err2) {
                    if (err2) {
                        fs.unlink(tmpFile, function() {});
                    }
                    connection.sendUTF(err2 ? 'img_err' : 'img_ok');
                });
            });
            return;
        }

        if (message.type !== 'utf8') {
            return;
        }
        if (typeof message.utf8Data !== 'string' || message.utf8Data.length > MAX_TEXT_BYTES) {
            connection.sendUTF('no');
            return;
        }

        let json;
        try {
            json = JSON.parse(message.utf8Data);
        } catch (e) {
            recordAuthFailure(ip);
            connection.sendUTF('no');
            return;
        }
        if (!json || typeof json !== 'object' || Array.isArray(json)) {
            recordAuthFailure(ip);
            connection.sendUTF('no');
            return;
        }

        const expectedCrc = md5(`${origin}|${passwd}`);
        if (timingSafeStringEqual(json.crc, expectedCrc)) {
            connection.isAuthenticated = true;
            authFailures.delete(ip);
            connection.sendUTF("ok");
            if (json.tv === false || json.tv === true) {
                tvStatus = json.tv;
            }
            const state = {};
            for (const key of STATE_FIELDS) {
                if (Object.prototype.hasOwnProperty.call(json, key)) {
                    state[key] = json[key];
                }
            }
            fs.writeFile(myFile, JSON.stringify(state), 'utf8', function(err) {
                if (err) {
                    console.log(err);
                }
            });
        } else {
            const failures = recordAuthFailure(ip);
            connection.sendUTF("no");
            if (failures >= 5) {
                connection.close(1008, 'Authentication failed');
            }
        }
    });
});
