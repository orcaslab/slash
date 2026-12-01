/**
 * The MIT License (MIT)
 * Copyright (c) 2026 Advanced Micro Devices, Inc. All rights reserved.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy of this software
 * and associated documentation files (the "Software"), to deal in the Software without restriction,
 * including without limitation the rights to use, copy, modify, merge, publish, distribute,
 * sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all copies or
 * substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
 * NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
 * NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
 * DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
 */

/**
 * @file rm_contract.cpp
 * @brief The RM drain contract a design declares in its system map.
 */

#include <vrt/parser/rm_contract.hpp>

#include <libxml/parser.h>
#include <libxml/tree.h>

#include <cerrno>
#include <cstdlib>
#include <memory>
#include <stdexcept>

namespace vrt {
namespace {

uint64_t parseAddress(const xmlChar* text, const char* what) {
    if (text == nullptr) {
        throw std::runtime_error(std::string("system_map.xml: missing ") + what);
    }
    errno = 0;
    char* end = nullptr;
    const unsigned long long v =
        std::strtoull(reinterpret_cast<const char*>(text), &end, 0);
    if (errno != 0 || end == reinterpret_cast<const char*>(text) || *end != '\0') {
        throw std::runtime_error(std::string("system_map.xml: bad ") + what + " '" +
                                 reinterpret_cast<const char*>(text) + "'");
    }
    return static_cast<uint64_t>(v);
}

std::string childText(xmlNode* node, const char* name) {
    for (xmlNode* c = node->children; c != nullptr; c = c->next) {
        if (c->type == XML_ELEMENT_NODE && xmlStrcmp(c->name, BAD_CAST name) == 0) {
            xmlChar* t = xmlNodeGetContent(c);
            std::string s = t ? reinterpret_cast<const char*>(t) : "";
            xmlFree(t);
            return s;
        }
    }
    return "";
}

}  // namespace

vrtd_rm_contract readRmContract(const std::string& systemMapPath, uint8_t bar) {
    vrtd_rm_contract rm{};
    xmlDoc* doc = xmlReadFile(systemMapPath.c_str(), nullptr, 0);
    if (doc == nullptr) {
        throw std::runtime_error("Cannot parse " + systemMapPath);
    }
    std::unique_ptr<xmlDoc, void (*)(xmlDoc*)> guard(doc, xmlFreeDoc);
    xmlNode* root = xmlDocGetRootElement(doc);
    for (xmlNode* n = root ? root->children : nullptr; n != nullptr; n = n->next) {
        if (n->type != XML_ELEMENT_NODE) {
            continue;
        }
        if (xmlStrcmp(n->name, BAD_CAST "Firewall") == 0) {
            const std::string base = childText(n, "BaseAddress");
            rm.firewall_addr = parseAddress(BAD_CAST base.c_str(), "Firewall BaseAddress");
            rm.firewall_bar = bar;
            continue;
        }
        if (xmlStrcmp(n->name, BAD_CAST "Kernel") != 0) {
            continue;
        }
        for (xmlNode* c = n->children; c != nullptr; c = c->next) {
            if (c->type != XML_ELEMENT_NODE || xmlStrcmp(c->name, BAD_CAST "Drain") != 0) {
                continue;
            }
            if (rm.num_drain == VRTD_RM_DRAIN_MAX) {
                throw std::runtime_error("system_map.xml declares more than " +
                                         std::to_string(VRTD_RM_DRAIN_MAX) + " drain blocks");
            }
            const std::string base = childText(n, "BaseAddress");
            xmlChar* off = xmlGetProp(c, BAD_CAST "offset");
            xmlChar* id = xmlGetProp(c, BAD_CAST "id");
            xmlChar* ver = xmlGetProp(c, BAD_CAST "version");
            vrtd_rm_drain_block& b = rm.drain[rm.num_drain];
            try {
                b.addr = parseAddress(BAD_CAST base.c_str(), "Kernel BaseAddress") +
                         parseAddress(off, "Drain offset");
                b.id = static_cast<uint32_t>(parseAddress(id, "Drain id"));
                b.version = static_cast<uint8_t>(parseAddress(ver, "Drain version"));
            } catch (...) {
                xmlFree(off);
                xmlFree(id);
                xmlFree(ver);
                throw;
            }
            xmlFree(off);
            xmlFree(id);
            xmlFree(ver);
            b.bar = bar;
            if (b.version != VRTD_RM_DRAIN_VERSION) {
                throw std::runtime_error("system_map.xml: drain contract version " +
                                         std::to_string(b.version) + " is not supported");
            }
            rm.num_drain++;
        }
    }
    return rm;
}


}  // namespace vrt
