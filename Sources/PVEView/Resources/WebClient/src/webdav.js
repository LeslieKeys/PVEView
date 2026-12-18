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

function SpiceWebdavConn(o)
{
    DEBUG > 0 && console.log('SPICE webdav: created SPICE webdav channel');
    this.portName = null;
    this.portOpened = false;
    this.portInitialized = false;
    this.enabled = Boolean(o && o.parent && o.parent.webdav_enabled);
    this.dav_ws = null;
    this.pending_inbound = [];
    this.base_uri = o && o.uri ? o.uri : '';
    SpiceConn.apply(this, arguments);
}

SpiceWebdavConn.prototype = Object.create(SpiceConn.prototype);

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

SpiceWebdavConn.prototype.open_dav_socket = function()
{
    if (this.dav_ws && (this.dav_ws.readyState === WebSocket.OPEN || this.dav_ws.readyState === WebSocket.CONNECTING))
        return;

    var base = this.base_uri || (this.ws ? this.ws.url : '');
    if (!base)
        return;
    var davUrl = base.replace(/\/$/, '') + '/webdav';
    var ws = new WebSocket(davUrl, 'binary');
    ws.binaryType = 'arraybuffer';
    this.dav_ws = ws;

    ws.addEventListener('open', () => {
        if (this.dav_ws !== ws)
            return;
        while (this.pending_inbound.length > 0 && ws.readyState === WebSocket.OPEN)
            ws.send(this.pending_inbound.shift());
        this.notify_status(this.portOpened ? 'active' : 'waiting');
    });

    ws.addEventListener('message', event => {
        if (this.dav_ws !== ws || !this.enabled || this.state !== 'ready')
            return;
        if (!(event.data instanceof ArrayBuffer) || event.data.byteLength === 0)
            return;
        var payload = new SpiceMsgcSpicevmcData(event.data);
        var mr = new SpiceMiniData();
        mr.build_msg(Constants.SPICE_MSGC_SPICEVMC_DATA, payload);
        this.send_msg(mr);
    });

    ws.addEventListener('close', () => {
        if (this.dav_ws === ws)
            this.dav_ws = null;
    });

    ws.addEventListener('error', () => {
        if (this.dav_ws === ws)
            this.notify_status('error', '本地 WebDAV 桥接连接异常');
    });
};

SpiceWebdavConn.prototype.close_dav_socket = function()
{
    this.pending_inbound = [];
    if (this.dav_ws)
    {
        var ws = this.dav_ws;
        this.dav_ws = null;
        try { ws.close(); } catch (_) {}
    }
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
        this.open_dav_socket();
        this.send_port_event(Constants.SPICE_PORT_EVENT_OPENED);
        this.notify_status(this.portOpened ? 'active' : 'waiting');
    }
    else
    {
        this.close_dav_socket();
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
            this.open_dav_socket();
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
            if (this.enabled)
            {
                this.close_dav_socket();
                this.open_dav_socket();
                this.send_port_event(Constants.SPICE_PORT_EVENT_OPENED);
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
            this.close_dav_socket();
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
        this.open_dav_socket();
        if (this.dav_ws && this.dav_ws.readyState === WebSocket.OPEN)
            this.dav_ws.send(msg.data);
        else if (this.dav_ws && this.dav_ws.readyState === WebSocket.CONNECTING)
            this.pending_inbound.push(msg.data);
        return true;
    }

    return false;
};

SpiceWebdavConn.prototype.cleanup = function()
{
    this.close_dav_socket();
    SpiceConn.prototype.cleanup.call(this);
};

export {
    SpiceWebdavConn,
};
