"use strict";
/*
   This file is part of spice-html5 / PVEView.

   spice-html5 is free software: you can redistribute it and/or modify
   it under the terms of the GNU Lesser General Public License as published by
   the Free Software Foundation, either version 3 of the License, or
   (at your option) any later version.

   spice-html5 is distributed in the hope that it will be useful,
   but WITHOUT ANY WARRANTY; without even the implied warranty of
   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
   GNU Lesser General Public License for more details.

   You should have received a copy of the GNU Lesser General Public License
   along with spice-html5.  If not, see <http://www.gnu.org/licenses/>.
*/

import { Constants } from './enums.js';
import { DEBUG, arraybuffer_to_str } from './utils.js';
import { SpiceConn } from './spiceconn.js';
import {
    SpiceMiniData,
    SpiceMsgPortInit,
    SpiceMsgcPortEvent,
    SpiceMsgcSpicevmcData,
} from './spicemsg.js';

function arrayBufferToBase64(buffer)
{
    var bytes = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
    var chunks = [];
    var chunkSize = 0x8000;
    for (var i = 0; i < bytes.length; i += chunkSize)
        chunks.push(String.fromCharCode.apply(null, bytes.subarray(i, i + chunkSize)));
    return btoa(chunks.join(''));
}

function base64ToUint8Array(base64)
{
    var binary = atob(base64);
    var len = binary.length;
    var bytes = new Uint8Array(len);
    for (var i = 0; i < len; i++)
        bytes[i] = binary.charCodeAt(i);
    return bytes;
}

function SpiceWebdavConn(o)
{
    DEBUG > 0 && console.log('SPICE webdav: created SPICE webdav channel');
    this.portName = null;
    this.portOpened = false;
    this.portInitialized = false;
    this.enabled = Boolean(o && o.parent && o.parent.webdav_enabled);
    this.bridgeOpen = false;
    SpiceConn.apply(this, arguments);
    this.register_native_receiver();
}

SpiceWebdavConn.prototype = Object.create(SpiceConn.prototype);

SpiceWebdavConn.prototype.register_native_receiver = function()
{
    var self = this;
    window.__pveviewWebDAVSend = function(base64)
    {
        if (!self.enabled || self.state !== 'ready' || !base64)
            return;
        var bytes = base64ToUint8Array(base64);
        if (bytes.byteLength === 0)
            return;
        var payload = new SpiceMsgcSpicevmcData(bytes);
        var mr = new SpiceMiniData();
        mr.build_msg(Constants.SPICE_MSGC_SPICEVMC_DATA, payload);
        self.send_msg(mr);
    };
};

SpiceWebdavConn.prototype.post_native = function(payload)
{
    if (window.webkit && window.webkit.messageHandlers.pveviewWebDAV)
        window.webkit.messageHandlers.pveviewWebDAV.postMessage(payload);
};

SpiceWebdavConn.prototype.notify_status = function(state, detail)
{
    if (this.parent && typeof this.parent.onwebdavstatus === 'function')
    {
        this.parent.onwebdavstatus({
            state: state,
            portName: this.portName || 'org.spice-space.webdav.0',
            portOpened: this.portOpened,
            enabled: this.enabled,
            detail: detail || ''
        });
    }
};

SpiceWebdavConn.prototype.send_port_event = function(eventCode)
{
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN)
        return;
    var ev = new SpiceMsgcPortEvent(eventCode);
    var mr = new SpiceMiniData();
    mr.build_msg(Constants.SPICE_MSGC_PORT_EVENT, ev);
    this.send_msg(mr);
};

SpiceWebdavConn.prototype.open_dav_bridge = function()
{
    if (this.bridgeOpen)
        return;
    this.bridgeOpen = true;
    this.register_native_receiver();
    this.post_native({ op: 'open' });
};

SpiceWebdavConn.prototype.close_dav_bridge = function()
{
    if (!this.bridgeOpen)
        return;
    this.bridgeOpen = false;
    this.post_native({ op: 'close' });
};

SpiceWebdavConn.prototype.set_enabled = function(enabled)
{
    this.enabled = Boolean(enabled);
    if (!this.portInitialized)
    {
        this.notify_status(this.enabled ? 'waiting' : 'disabled');
        return;
    }

    if (this.enabled)
    {
        this.open_dav_bridge();
        this.send_port_event(Constants.SPICE_PORT_EVENT_OPENED);
        this.notify_status(this.portOpened ? 'active' : 'waiting');
    }
    else
    {
        this.close_dav_bridge();
        this.send_port_event(Constants.SPICE_PORT_EVENT_CLOSED);
        this.notify_status('disabled');
    }
};

SpiceWebdavConn.prototype.process_channel_message = function(msg)
{
    if (msg.type == Constants.SPICE_MSG_PORT_INIT)
    {
        var m = new SpiceMsgPortInit(msg.data);
        this.portName = arraybuffer_to_str(new Uint8Array(m.name)).replace(/\0+$/, '');
        this.portOpened = Boolean(m.opened);
        this.portInitialized = true;
        this.log_info('SPICE WebDAV port initialized: ' + this.portName + ' (opened=' + this.portOpened + ')');

        if (this.parent && this.parent.webdav_enabled !== undefined)
            this.enabled = Boolean(this.parent.webdav_enabled);

        if (this.enabled)
        {
            this.open_dav_bridge();
            this.send_port_event(Constants.SPICE_PORT_EVENT_OPENED);
            this.notify_status(this.portOpened ? 'active' : 'waiting');
        }
        else
        {
            this.notify_status('disabled');
        }
        return true;
    }
    else if (msg.type == Constants.SPICE_MSG_PORT_EVENT)
    {
        var ev = new Uint8Array(msg.data);
        var eventCode = ev.length > 0 ? ev[0] : -1;
        if (eventCode === Constants.SPICE_PORT_EVENT_OPENED)
        {
            this.portOpened = true;
            this.log_info('SPICE WebDAV port opened by guest (' + (this.portName || 'webdav') + ')');
            if (this.enabled)
            {
                this.close_dav_bridge();
                this.open_dav_bridge();
                this.notify_status('active');
            }
            else
            {
                this.notify_status('disabled');
            }
        }
        else if (eventCode === Constants.SPICE_PORT_EVENT_CLOSED)
        {
            this.portOpened = false;
            this.log_info('SPICE WebDAV port closed by guest');
            this.close_dav_bridge();
            this.notify_status(this.enabled ? 'waiting' : 'disabled');
        }
        return true;
    }
    else if (msg.type == Constants.SPICE_MSG_SPICEVMC_DATA)
    {
        if (!this.enabled)
            return true;
        if (!this.portOpened)
        {
            this.portOpened = true;
            this.notify_status('active');
        }
        this.open_dav_bridge();
        this.post_native({ op: 'data', data: arrayBufferToBase64(msg.data) });
        return true;
    }

    return false;
};

SpiceWebdavConn.prototype.cleanup = function()
{
    this.close_dav_bridge();
    window.__pveviewWebDAVSend = null;
    SpiceConn.prototype.cleanup.call(this);
};

export {
    SpiceWebdavConn,
};
